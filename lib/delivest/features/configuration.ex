defmodule Delivest.Features.Configuration do
  @moduledoc "Changes host-managed gates and their background schedules in one transaction."
  import Ecto.Query

  alias Delivest.{Background, Repo}
  alias Delivest.Features.{Gate, Gates, Registry}
  alias Delivest.Identity.Branch

  @doc "Host-only mutation. Dependencies enable together; disabling requires a matching dependent preview."
  def configure(feature, scope, enabled, opts) when is_boolean(enabled) and is_list(opts) do
    with {:ok, key} <- Gates.scope_key(scope),
         true <- Registry.known?(feature),
         actor when is_binary(actor) and byte_size(actor) > 0 <- Keyword.get(opts, :actor),
         :ok <- Gates.valid_branch(scope) do
      changes =
        if enabled,
          do: Gates.closure(feature),
          else: [feature | Gates.transitive_dependents(feature)] |> Enum.uniq()

      Repo.transaction(fn ->
        gates = ensure_and_lock(changes, key)

        if enabled and key == "franchise" and
             not Keyword.get(opts, :selected_integration_branches, false) do
          preview = activation_preview(changes, gates, Keyword.get(opts, :activation_branch))

          crosses_scope? = not is_nil(opts[:activation_branch]) and preview.features != []

          if (crosses_scope? or preview.branches != []) and opts[:confirm_activation] != preview,
            do: Repo.rollback({:activation_required, preview})
        end

        active_dependents =
          Enum.filter(Gates.transitive_dependents(feature), &Gates.enabled_in?(&1, key, gates))

        preview = Gates.dependent_preview(feature, key, gates)

        if not enabled and active_dependents != [] and
             Keyword.get(opts, :confirm_dependents) != preview,
           do: Repo.rollback({:dependent_features, preview})

        now = DateTime.utc_now() |> DateTime.truncate(:microsecond)
        order = if enabled, do: changes, else: Enum.reverse(changes)

        Enum.each(order, fn name ->
          gate = gates[{name, key}]

          if gate.enabled != enabled do
            updated =
              Repo.update!(
                Ecto.Changeset.change(gate, enabled: enabled, generation: gate.generation + 1)
              )

            Repo.insert_all("feature_audits", [
              %{
                feature: name,
                scope_key: key,
                enabled: enabled,
                generation: updated.generation,
                actor: actor,
                inserted_at: now
              }
            ])

            if key != "franchise" do
              Repo.update_all(
                from(g in Gate,
                  where: g.feature == ^name and g.scope_key == "franchise"
                ),
                inc: [generation: 1]
              )
            end

            Background.feature_changed(name, scope, enabled)
          end
        end)

        Repo.get_by!(Gate, feature: feature, scope_key: key)
      end)
      |> tap(fn
        {:ok, _} ->
          Phoenix.PubSub.broadcast(
            Delivest.PubSub,
            "analytics:visibility",
            :analytics_visibility_changed
          )

        _ ->
          :ok
      end)
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  def configure(_feature, _scope, _enabled, _opts), do: {:error, :invalid_configuration}

  defp ensure_and_lock(names, key) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    entries =
      for name <- Enum.sort(names),
          scope_key <- Enum.uniq(["franchise", key]),
          do: %{
            feature: name,
            scope_key: scope_key,
            enabled:
              scope_key == "franchise" and Delivest.Integrations.StaffAccess.permission?(name),
            generation: 0,
            inserted_at: now,
            updated_at: now
          }

    Repo.insert_all(Gate, entries, on_conflict: :nothing, conflict_target: [:feature, :scope_key])
    lock_existing(names, key)
  end

  defp lock_existing(names, key) do
    # Lock acquisition order must not depend on the query planner's row order.
    keys = for name <- names, scope_key <- Enum.uniq(["franchise", key]), do: {name, scope_key}
    Gates.lock_keys(keys |> Enum.uniq() |> Enum.sort(), :update)
  end

  defp activation_preview(names, gates, target_branch) do
    disabled = Enum.filter(names, fn name -> !gates[{name, "franchise"}].enabled end)
    target_key = if target_branch, do: "branch:" <> target_branch, else: "franchise"

    children =
      Repo.all(
        from g in Gate,
          where:
            g.feature in ^disabled and g.enabled and g.scope_key != "franchise" and
              g.scope_key != ^target_key,
          order_by: [g.feature, g.scope_key]
      )

    ids =
      Enum.flat_map(children, fn g ->
        case g.scope_key do
          "branch:" <> id -> [id]
          _ -> []
        end
      end)

    branches =
      Repo.all(
        from b in Branch,
          where: b.id in ^ids and is_nil(b.deleted_at),
          order_by: b.id,
          select: %{id: b.id, name: b.name}
      )

    parents =
      Enum.map(Enum.sort(names), fn name ->
        g = gates[{name, "franchise"}]
        {name, g.enabled, g.generation}
      end)

    fingerprint =
      {target_key, parents, Enum.map(children, &{&1.feature, &1.scope_key, &1.generation}),
       branches}
      |> :erlang.term_to_binary()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    %{features: disabled, branches: branches, fingerprint: fingerprint}
  end
end
