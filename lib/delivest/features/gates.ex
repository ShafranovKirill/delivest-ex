defmodule Delivest.Features.Gates do
  @moduledoc "Reads feature gates and checks generation under publication locks."
  import Ecto.Query

  alias Delivest.Repo
  alias Delivest.Features.{Gate, Registry}
  alias Delivest.Identity.Branch

  def enabled?(feature, scope), do: match?({:ok, _}, snapshot(feature, scope))

  @doc "Read a feature's dependency gates for many known branch IDs in one database snapshot."
  def enabled_branches(feature, ids) when is_list(ids) do
    if Registry.known?(feature) do
      canonical =
        ids
        |> Enum.flat_map(fn id ->
          case Ecto.UUID.cast(id) do
            {:ok, value} -> [value]
            _ -> []
          end
        end)
        |> Enum.uniq()

      keys = ["franchise" | Enum.map(canonical, &("branch:" <> &1))]
      names = closure(feature)

      gates =
        Repo.all(
          from g in Gate,
            where: g.feature in ^names and g.scope_key in ^keys
        )
        |> Map.new(&{{&1.feature, &1.scope_key}, &1})

      canonical
      |> Enum.filter(fn id ->
        key = "branch:" <> id
        Enum.all?(names, &enabled_in?(&1, key, gates))
      end)
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  def enabled_branches(_, _), do: MapSet.new()

  @doc "Read several feature dependency closures for known branches in one query."
  def enabled_branches_many(features, ids) when is_list(features) and is_list(ids) do
    canonical =
      ids
      |> Enum.flat_map(fn id ->
        case Ecto.UUID.cast(id) do
          {:ok, value} -> [value]
          _ -> []
        end
      end)
      |> Enum.uniq()

    known = Enum.filter(Enum.uniq(features), &Registry.known?/1)
    names = known |> Enum.flat_map(&closure/1) |> Enum.uniq()
    keys = ["franchise" | Enum.map(canonical, &("branch:" <> &1))]

    gates =
      if names == [] or canonical == [] do
        %{}
      else
        Repo.all(from g in Gate, where: g.feature in ^names and g.scope_key in ^keys)
        |> Map.new(&{{&1.feature, &1.scope_key}, &1})
      end

    Map.new(features, fn feature ->
      enabled =
        if feature in known do
          dependencies = closure(feature)

          canonical
          |> Enum.filter(fn id ->
            key = "branch:" <> id
            Enum.all?(dependencies, &enabled_in?(&1, key, gates))
          end)
          |> MapSet.new()
        else
          MapSet.new()
        end

      {feature, enabled}
    end)
  end

  def snapshot(feature, scope) do
    with {:ok, key} <- scope_key(scope),
         true <- Registry.known?(feature),
         :ok <- valid_branch(scope) do
      gates = read_gates(closure(feature), key)
      parent = gates[{feature, "franchise"}]
      child = if key == "franchise", do: nil, else: gates[{feature, key}]

      if Enum.all?(closure(feature), &enabled_in?(&1, key, gates)) do
        {:ok, %{franchise: parent.generation, branch: if(child, do: child.generation)}}
      else
        {:error, :disabled}
      end
    else
      _ -> {:error, :disabled}
    end
  end

  @doc "Read several feature snapshots for one scope with one branch check and one gate query."
  def snapshots(features, scope) when is_list(features) do
    with {:ok, key} <- scope_key(scope),
         :ok <- valid_branch(scope) do
      known = Enum.filter(Enum.uniq(features), &Registry.known?/1)
      names = known |> Enum.flat_map(&closure/1) |> Enum.uniq()
      gates = if names == [], do: %{}, else: read_gates(names, key)

      Map.new(features, fn feature ->
        result =
          if feature in known do
            dependencies = closure(feature)
            parent = gates[{feature, "franchise"}]
            child = if key == "franchise", do: nil, else: gates[{feature, key}]

            if Enum.all?(dependencies, &enabled_in?(&1, key, gates)) do
              {:ok, %{franchise: parent.generation, branch: if(child, do: child.generation)}}
            else
              {:error, :disabled}
            end
          else
            {:error, :disabled}
          end

        {feature, result}
      end)
    else
      _ -> Map.new(features, &{&1, {:error, :disabled}})
    end
  end

  def still_enabled?(feature, scope, generation),
    do: snapshot(feature, scope) == {:ok, generation}

  @doc "Lock the complete dependency closure in canonical order for a short publication."
  def with_enabled(feature, scope, generation, fun) when is_function(fun, 0) do
    with_enabled_many([{feature, scope, generation}], fun)
  end

  @doc "Publish under the union of feature dependencies, locking each gate once in canonical order."
  def with_enabled_many(requests, fun)
      when is_list(requests) and requests != [] and is_function(fun, 0) do
    Repo.transaction(fn ->
      case validate_and_publish(requests, fun) do
        {:ok, value} -> value
        {:error, :disabled} -> Repo.rollback(:disabled)
      end
    end)
  end

  def with_enabled_many(_, _), do: {:error, :disabled}

  @doc "Publish inside an existing transaction without rolling it back when a gate changed."
  def publish_if_enabled(requests, fun)
      when is_list(requests) and requests != [] and is_function(fun, 0) do
    if Repo.in_transaction?(),
      do: validate_and_publish(requests, fun),
      else: {:error, :not_in_transaction}
  end

  def publish_if_enabled(_, _), do: {:error, :disabled}

  defp validate_and_publish(requests, fun) do
    with {:ok, entries} <- prepare_publication(requests) do
      gate_keys =
        entries
        |> Enum.flat_map(fn {feature, key, _} ->
          for name <- closure(feature),
              scope_key <- Enum.uniq(["franchise", key]),
              do: {name, scope_key}
        end)
        |> Enum.uniq()
        |> Enum.sort()

      gates = lock_keys(gate_keys, :share)

      valid =
        Enum.all?(entries, fn {feature, key, token} ->
          parent = gates[{feature, "franchise"}]
          child = gates[{feature, key}]

          ((Enum.all?(closure(feature), &enabled_in?(&1, key, gates)) and parent) &&
             parent.generation == token.franchise) and
            (key == "franchise" or (child && child.generation == token.branch))
        end)

      if valid, do: {:ok, fun.()}, else: {:error, :disabled}
    end
  end

  defp prepare_publication(requests) do
    Enum.reduce_while(requests, {:ok, []}, fn {feature, scope, token}, {:ok, acc} ->
      with true <- Registry.known?(feature),
           {:ok, key} <- scope_key(scope),
           :ok <- valid_branch(scope),
           %{franchise: franchise} <- token,
           true <- is_integer(franchise) do
        {:cont, {:ok, [{feature, key, token} | acc]}}
      else
        _ -> {:halt, {:error, :disabled}}
      end
    end)
  end

  def disable_preview(feature, scope) do
    with {:ok, key} <- scope_key(scope), true <- Registry.known?(feature) do
      names = [feature | transitive_dependents(feature)]
      gates = read_gates(names, key)
      {:ok, dependent_preview(feature, key, gates)}
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def dependent_preview(feature, key, gates) do
    dependents =
      transitive_dependents(feature)
      |> Enum.filter(&enabled_in?(&1, key, gates))
      |> Enum.sort()

    fingerprint =
      [feature | transitive_dependents(feature)]
      |> Enum.sort()
      |> Enum.flat_map(fn name ->
        for scope <- Enum.uniq(["franchise", key]) do
          gate = gates[{name, scope}]
          {name, scope, gate && gate.enabled, gate && gate.generation}
        end
      end)
      |> :erlang.term_to_binary()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    %{features: dependents, fingerprint: fingerprint}
  end

  def closure(feature),
    do:
      Registry.dependencies(feature)
      |> Enum.flat_map(&closure/1)
      |> Kernel.++([feature])
      |> Enum.uniq()

  def transitive_dependents(feature),
    do:
      Registry.dependents(feature)
      |> Enum.flat_map(&[&1 | transitive_dependents(&1)])
      |> Enum.uniq()

  def enabled_in?(name, key, gates) do
    parent = gates[{name, "franchise"}]
    child = gates[{name, key}]
    parent && parent.enabled && child && child.enabled
  end

  def lock_keys(keys, mode) do
    for(
      {name, scope_key} <- keys,
      gate =
        Repo.one(gate_lock_query(name, scope_key, mode)),
      gate != nil,
      do: gate
    )
    |> Map.new(&{{&1.feature, &1.scope_key}, &1})
  end

  defp gate_lock_query(name, scope_key, :share),
    do:
      from(g in Gate, where: g.feature == ^name and g.scope_key == ^scope_key, lock: "FOR SHARE")

  defp gate_lock_query(name, scope_key, :update),
    do:
      from(g in Gate, where: g.feature == ^name and g.scope_key == ^scope_key, lock: "FOR UPDATE")

  defp read_gates(names, key) do
    keys = Enum.uniq(["franchise", key])

    Repo.all(from g in Gate, where: g.feature in ^names and g.scope_key in ^keys)
    |> Map.new(&{{&1.feature, &1.scope_key}, &1})
  end

  def valid_branch(:franchise), do: :ok

  def valid_branch({:branch, id}) do
    {:ok, "branch:" <> canonical} = scope_key({:branch, id})

    if Repo.exists?(from b in Branch, where: b.id == ^canonical and is_nil(b.deleted_at)),
      do: :ok,
      else: {:error, :unknown_branch}
  end

  def scope_key(:franchise), do: {:ok, "franchise"}

  def scope_key({:branch, id}) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, canonical} -> {:ok, "branch:" <> canonical}
      :error -> {:error, :invalid_scope}
    end
  end

  def scope_key(_), do: {:error, :invalid_scope}

  def parse_scope("franchise"), do: :franchise
  def parse_scope("branch:" <> id), do: {:branch, id}
  def parse_scope(_), do: nil
end
