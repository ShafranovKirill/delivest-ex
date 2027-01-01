defmodule Delivest.Relations.Ownership do
  @moduledoc "The single declaration of catalog ownership pairs."
  @behaviour Relix.Relations.Provider
  import Ecto.Query
  alias Relix.Relations.Preloaded
  alias Delivest.Relations.{Context, Directory, EntityRelation}

  @pairs [
    %{
      type: :product,
      table: "products",
      forward: :branch_products,
      reverse: :product_owners,
      target_delete: :keep_on_soft_delete,
      effects: [:menu, :dependent_stories]
    },
    %{
      type: :category,
      table: "categories",
      forward: :branch_categories,
      reverse: :category_owners,
      target_delete: :detach_on_delete,
      effects: [:menu]
    },
    %{
      type: :stock,
      table: "stocks",
      forward: :branch_stocks,
      reverse: :stock_owners,
      target_delete: :detach_on_delete,
      effects: [:stories]
    }
  ]

  def pairs, do: @pairs

  def pair(target_type) when is_binary(target_type) do
    Enum.find(@pairs, &(target_type == Macro.camelize(Atom.to_string(&1.type))))
  end

  def pair(_), do: nil

  @impl true
  def definitions do
    read = %{
      consumer: :service,
      limits: :internal,
      archive: :retained,
      denial_test: "test/delivest/relations_directory_test.exs",
      budget: 1
    }

    write = %{
      consumer: :editor,
      limits: :internal,
      archive: :active,
      denial_test: "test/delivest/relations_directory_test.exs",
      authority: :edit_all,
      effects: [:menu]
    }

    questions =
      Enum.flat_map(@pairs, fn pair ->
        base = %{
          version: if(pair.type in [:product, :category], do: 2, else: 1),
          scope: :installation,
          policy: :service,
          cardinality: :many_to_many,
          identity: :target,
          sources: [:direct],
          lifecycle: :retained,
          ordering: [{:target_id, :asc, :last}],
          definition: "lib/delivest/relations/ownership.ex"
        }

        fact = %{
          identity: :typed_pair,
          metadata: :json_object,
          from_policy: :edit_all,
          to_policy: :edit_all
        }

        [
          Map.merge(base, %{
            key: pair.forward,
            inverse: pair.reverse,
            from: :branch,
            to: pair.type,
            fact: fact,
            operations: %{
              grouped: read,
              union: read,
              exists: read,
              attach: %{write | effects: pair.effects},
              detach: %{write | archive: :maintenance, effects: pair.effects}
            }
          })
          |> maybe_forward_search(pair, read),
          Map.merge(base, %{
            key: pair.reverse,
            inverse: pair.forward,
            from: pair.type,
            to: :branch,
            operations: %{grouped: read, exists: read}
          })
          |> maybe_reverse_preloaded(pair, read)
        ]
      end)

    %{
      types: %{branch: :uuid, product: :uuid, category: :uuid, stock: :uuid},
      scopes: [:installation],
      policies: [:service, :edit_all],
      lifecycles: [:retained, :active, :maintenance],
      projections: %{owner_ids: %{}},
      filters: %{},
      questions: questions,
      limits: %{
        snapshot: %{
          string_bytes: 4096,
          token_bytes: 64,
          page_default: 20,
          page_max: 100,
          sources_max: 256,
          group_default: 20,
          group_max: 20,
          items_max: 67_108_864
        },
        internal: %{
          string_bytes: 4096,
          token_bytes: 64,
          page_default: 20,
          page_max: 100,
          sources_max: 256,
          group_default: 20,
          group_max: 20,
          items_max: 4096
        }
      }
    }
  end

  defp maybe_forward_search(question, %{type: type}, read)
       when type in [:product, :category] do
    profile =
      Map.merge(read, %{
        denial_test: "test/delivest/relations_020_contract_test.exs",
        modes: [:any, :all],
        targets_max: 256,
        input_bytes: 65_536,
        output_bytes: 65_536,
        timeout_ms: 5_000
      })

    put_in(question, [:operations, :search_set], profile)
  end

  defp maybe_forward_search(question, _, _), do: question

  defp maybe_reverse_preloaded(question, %{type: type}, read)
       when type in [:product, :category] do
    Map.merge(question, %{
      projection: :owner_ids,
      traversal: :stable,
      preloaded: %{
        operations: %{
          sequence: %{
            read
            | limits: :snapshot,
              denial_test: "test/delivest/relations_020_contract_test.exs"
          }
        },
        required: [],
        optional: [],
        comparison: :native
      }
    })
  end

  defp maybe_reverse_preloaded(question, _, _), do: question

  @impl true
  def read(
        context,
        %{
          key: {:ownership, _} = key,
          version: version,
          scope: :installation,
          order: order,
          filters: %{},
          operation: {:exists, source, target}
        } = input
      ) do
    with :ok <- Context.authorize(context, :service),
         {:ok, q} <- Relix.Relations.lookup(Directory, key),
         {:ok, _} <- Relix.Relations.operation(q, :exists),
         true <-
           map_size(input) == 6 and input.filters == %{} and order == q.ordering and
             version == q.version,
         :ok <- valid_ref(q.from, source),
         :ok <- valid_ref(q.to, target) do
      exists(context.repo, q, source, target)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :unavailable}
  end

  def read(_context, _input), do: {:error, :forbidden}
  @impl true
  def load_set(
        context,
        %{
          key: {:ownership, _} = key,
          version: version,
          scope: :installation,
          order: order,
          operation: {action, sources},
          items_max: max
        } = input
      )
      when action in [:grouped, :union] and is_list(sources) and is_integer(max) do
    with :ok <- Context.authorize(context, :service),
         {:ok, q} <- Relix.Relations.lookup(Directory, key),
         {:ok, profile} <- Relix.Relations.operation(q, action),
         true <-
           map_size(input) == 6 and version == q.version and order == q.ordering and
             max == profile.limits.items_max and length(sources) <= profile.limits.sources_max,
         :ok <- valid_sources(q.from, sources) do
      fetch_set(context.repo, q, action, sources, max)
    else
      false -> {:error, :invalid_input}
      error -> error
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :unavailable}
  end

  def load_set(_context, _input), do: {:error, :forbidden}

  @impl true
  def authorize_projection(grant, request) do
    case Process.get({__MODULE__, grant}) do
      {pid, ^request} when pid == self() -> :ok
      _ -> {:error, :forbidden}
    end
  end

  @doc "Check one complete owner array returned by a fresh ordered JOIN."
  def valid_owner_snapshot?(type_string, target_uuid, owner_ids)
      when type_string in ["Product", "Category"] and is_list(owner_ids) do
    with pair when not is_nil(pair) <- pair(type_string),
         {:ok, target} <- EntityRelation.uuid(target_uuid),
         :ok <- Context.authorize(Context.service(Delivest.Repo), :service) do
      key = {:ownership, pair.reverse}
      source = {pair.type, target}
      origin = %{kind: :direct}
      query = %{key: key, scope: :installation}
      op = {:sequence, source}
      grant = make_ref()

      case Preloaded.prepare(Directory, grant, query, op) do
        {:ok, request} ->
          Process.put({__MODULE__, grant}, {self(), Map.put(request, :origin, origin)})
          stream = Stream.concat(owner_ids, [{:done, origin}])

          try do
            Preloaded.validate(Directory, grant, query, op, {:sequence, stream, origin},
              project: fn id, _ -> %{target: {:branch, id}, fields: %{}} end,
              expected_count: length(owner_ids)
            ) == :ok
          after
            Process.delete({__MODULE__, grant})
          end

        _ ->
          false
      end
    else
      _ -> false
    end
  end

  def valid_owner_snapshot?(_, _, _), do: false

  @impl true
  def search(
        context,
        %{
          action: :search_set,
          directory: Directory,
          key: {:ownership, key},
          version: 2,
          policy: :service,
          from: :branch,
          to: target_type,
          sources: sources,
          targets: targets,
          mode: mode,
          filters: %{},
          scope: :installation,
          order: [{:target_id, :asc, :last}],
          timeout_ms: timeout,
          budget: 1,
          limit: limit
        } = request
      )
      when key in [:branch_products, :branch_categories] and mode in [:any, :all] do
    with :ok <- Context.authorize(context, :service),
         {:ok, q} <- Relix.Relations.lookup(Directory, {:ownership, key}),
         {:ok, profile} <- Relix.Relations.operation(q, :search_set),
         true <-
           q.version == 2 and q.from == :branch and q.to == target_type and
             q.to in [:product, :category] and map_size(request) == 16 and
             map_size(request.filters) == 0,
         true <-
           is_list(sources) and length(sources) <= profile.limits.sources_max and
             valid_sources(:branch, sources) == :ok,
         true <-
           (targets == :any or
              (is_list(targets) and length(targets) <= profile.targets_max and
                 valid_sources(q.to, targets) == :ok)) and
             limit == profile.limits.items_max and timeout == profile.timeout_ms and
             request.budget == profile.budget do
      search_rows(context.repo, q, sources, targets, mode, limit, timeout)
    else
      _ -> {:error, :forbidden}
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :unavailable}
  end

  def search(_, _), do: {:error, :forbidden}

  defp search_rows(_repo, _q, [], _targets, _mode, _limit, _timeout), do: {:ok, []}
  defp search_rows(_repo, _q, _sources, [], _mode, _limit, _timeout), do: {:ok, []}

  defp search_rows(repo, q, sources, targets, mode, limit, timeout) do
    branch_ids = Enum.map(sources, &elem(&1, 1))
    type = Macro.camelize(Atom.to_string(q.to))

    base =
      from er in EntityRelation,
        where: er.from_entity_type == "Branch" and er.to_entity_type == ^type,
        where: er.from_id in ^branch_ids

    base =
      if targets == :any,
        do: base,
        else: from(er in base, where: er.to_id in ^Enum.map(targets, &elem(&1, 1)))

    base = from er in base, order_by: er.to_id, limit: ^(limit + 1), select: er.to_id

    query =
      cond do
        length(branch_ids) == 1 ->
          base

        mode == :any ->
          distinct(base, true)

        true ->
          from er in base,
            group_by: er.to_id,
            having: count(er.from_id) == ^length(branch_ids)
      end

    rows = repo.all(query, timeout: timeout)

    if length(rows) > limit,
      do: {:error, :unavailable},
      else: {:ok, Enum.map(rows, &{q.to, &1})}
  end

  @impl true
  def command(context, input), do: Delivest.Relations.Command.command(context, input)

  defp valid_sources(type, sources) do
    if Enum.all?(sources, &(valid_ref(type, &1) == :ok)) and
         length(Enum.uniq(sources)) == length(sources),
       do: :ok,
       else: {:error, :invalid_input}
  end

  defp valid_ref(type, ref) do
    case Relix.Relations.reference(Directory, type, ref) do
      {:ok, ^ref} -> :ok
      _ -> {:error, :invalid_input}
    end
  end

  defp exists(repo, q, source, target) do
    {source_column, target_column, from_type, to_type} = columns(q)
    source_id = elem(source, 1)
    target_id = elem(target, 1)

    query =
      from er in EntityRelation,
        where:
          field(er, ^source_column) == ^source_id and field(er, ^target_column) == ^target_id,
        where: er.from_entity_type == ^from_type and er.to_entity_type == ^to_type

    case repo.exists?(query) do
      value when is_boolean(value) -> {:ok, %{value: value, origin: %{kind: :direct}}}
      _ -> {:error, :invalid_reply}
    end
  end

  defp fetch_set(_repo, _q, :grouped, [], _max), do: {:ok, %{}}
  defp fetch_set(_repo, _q, :union, [], _max), do: {:ok, []}

  defp fetch_set(repo, q, :grouped, [{_, source_id} = source], max) do
    {source_column, target_column, from_type, to_type} = columns(q)

    query =
      from er in EntityRelation,
        where: field(er, ^source_column) == ^source_id,
        where: er.from_entity_type == ^from_type and er.to_entity_type == ^to_type,
        order_by: [asc: field(er, ^target_column)],
        limit: ^(max + 1),
        select: field(er, ^target_column)

    rows = repo.all(query)

    if length(rows) > max do
      {:error, :unavailable}
    else
      with {:ok, targets} <- ordered_targets(q, rows), do: {:ok, %{source => targets}}
    end
  end

  defp fetch_set(repo, q, action, sources, max) do
    {source_column, target_column, from_type, to_type} = columns(q)
    ids = Enum.map(sources, &elem(&1, 1))

    base =
      from er in EntityRelation,
        where: field(er, ^source_column) in ^ids,
        where: er.from_entity_type == ^from_type and er.to_entity_type == ^to_type

    query =
      case action do
        :grouped ->
          from er in base,
            order_by: [asc: field(er, ^source_column), asc: field(er, ^target_column)],
            limit: ^(max + 1),
            select: {field(er, ^source_column), field(er, ^target_column)}

        :union ->
          from er in base,
            distinct: true,
            order_by: [asc: field(er, ^target_column)],
            limit: ^(max + 1),
            select: field(er, ^target_column)
      end

    rows = repo.all(query)

    if length(rows) > max do
      {:error, :unavailable}
    else
      set_result(q, action, sources, rows)
    end
  end

  defp set_result(q, :grouped, sources, rows) do
    groups = Map.new(sources, &{&1, []})

    result =
      Enum.reduce_while(rows, {:ok, groups, nil}, fn
        {source, target}, {:ok, acc, previous} ->
          source_ref = {q.from, source}
          target_ref = {q.to, target}
          pair = {source, target}

          if Map.has_key?(acc, source_ref) and valid_ref(q.to, target_ref) == :ok and
               (is_nil(previous) or previous < pair) do
            {:cont, {:ok, Map.update!(acc, source_ref, &[target_ref | &1]), pair}}
          else
            {:halt, {:error, :invalid_reply}}
          end

        _, _ ->
          {:halt, {:error, :invalid_reply}}
      end)

    case result do
      {:ok, acc, _} ->
        {:ok, Map.new(acc, fn {source, targets} -> {source, Enum.reverse(targets)} end)}

      error ->
        error
    end
  end

  defp set_result(q, :union, _sources, rows), do: ordered_targets(q, rows)

  defp ordered_targets(q, rows) do
    Enum.reduce_while(rows, {:ok, [], nil}, fn target, {:ok, acc, previous} ->
      ref = {q.to, target}

      if valid_ref(q.to, ref) == :ok and (is_nil(previous) or previous < target),
        do: {:cont, {:ok, [ref | acc], target}},
        else: {:halt, {:error, :invalid_reply}}
    end)
    |> case do
      {:ok, acc, _} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp columns(%{from: :branch, to: type}) when type in [:product, :category, :stock],
    do: {:from_id, :to_id, "Branch", type |> Atom.to_string() |> String.capitalize()}

  defp columns(%{from: type, to: :branch}) when type in [:product, :category, :stock],
    do: {:to_id, :from_id, "Branch", type |> Atom.to_string() |> String.capitalize()}
end
