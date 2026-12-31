defmodule Delivest.Relations.EntityRelations do
  import Ecto.Query
  alias Ecto.Changeset
  alias Delivest.Relations.{EntityRelation, Registry}
  alias Delivest.Repo

  @row_fields EntityRelation.__schema__(:fields) -- [:payload]

  def create_relation(repo, from_type, from_id, to_type, to_id) do
    attach(repo, from_type, from_id, to_type, to_id, %{}, :preserve)
  end

  def create_relation(repo, from_type, from_id, to_type, to_id, payload) do
    attach(repo, from_type, from_id, to_type, to_id, payload, :replace)
  end

  defp attach(repo, from_type, from_id, to_type, to_id, payload, mode) do
    changeset =
      EntityRelation.changeset(%EntityRelation{}, %{
        from_entity_type: from_type,
        from_id: from_id,
        to_entity_type: to_type,
        to_id: to_id,
        payload: payload
      })

    with {:ok, relation} <- Changeset.apply_action(changeset, :insert),
         {:ok, contract} <- Registry.fetch(from_type, to_type) do
      transact(repo, fn ->
        with :ok <- lock_ends(repo, contract, relation.from_id, relation.to_id, :attach),
             query = edge(from_type, relation.from_id, to_type, relation.to_id),
             {:ok, stored} <- get_or_insert(repo, query, changeset) do
          if mode == :replace and stored.payload != payload do
            repo.update(Changeset.change(stored, payload: payload))
          else
            {:ok, stored}
          end
        else
          {:missing, key} -> insert_error(changeset, key, "does not exist or is deleted")
          {:error, _} = error -> error
        end
      end)
    end
  end

  # Avoid even an empty write on a replay: statement triggers invalidate caches.
  # An external writer may still win the unique key. Its actual row (including
  # id and timestamps) must be read back before applying an explicit change.
  defp get_or_insert(repo, query, changeset) do
    # The legacy jsonb column is nullable and unconstrained. Decode it without
    # Ecto's :map loader so arrays and scalars can be rejected without a crash.
    locked =
      from er in query,
        lock: "FOR UPDATE",
        select:
          {struct(er, ^@row_fields),
           fragment("CASE WHEN jsonb_typeof(?) = 'object' THEN ? END", er.payload, er.payload)}

    case repo.one(locked) do
      nil -> insert_or_reload(repo, locked, changeset)
      stored -> validate_stored(stored, changeset)
    end
  end

  # ON CONFLICT DO NOTHING still fires statement triggers. A unique violation
  # rolls their effects back to the savepoint without aborting the caller.
  defp insert_or_reload(repo, locked, changeset) do
    case repo.insert(changeset, mode: :savepoint, returning: true) do
      {:error, %Changeset{} = failed} = error ->
        if edge_conflict?(failed) do
          case repo.one(locked) do
            nil -> insert_error(changeset, :to_id, "relation concurrently removed")
            stored -> validate_stored(stored, changeset)
          end
        else
          error
        end

      result ->
        result
    end
  end

  defp edge_conflict?(%Changeset{errors: [{_, {_, opts}}]}) do
    opts[:constraint] == :unique and opts[:constraint_name] == "entity_relations_unique_index"
  end

  defp edge_conflict?(_), do: false

  defp validate_stored({row, payload}, _) when is_map(payload),
    do: {:ok, %{row | payload: payload}}

  defp validate_stored(_, changeset),
    do: insert_error(changeset, :payload, "stored value must be a JSON object")

  defp insert_error(changeset, key, message) do
    changeset |> Changeset.add_error(key, message) |> Changeset.apply_action(:insert)
  end

  def delete_relation(repo \\ Repo, from_type, from_id, to_type, to_id) do
    with {:ok, contract} <- Registry.fetch(from_type, to_type),
         {:ok, source} <- EntityRelation.uuid(from_id),
         {:ok, target} <- EntityRelation.uuid(to_id) do
      {:ok, result} =
        transact(repo, fn ->
          query = edge(from_type, source, to_type, target)

          with :ok <- lock_ends(repo, contract, source, target, :detach),
               id when not is_nil(id) <-
                 repo.one(from er in query, select: er.id, lock: "FOR UPDATE") do
            {:ok, repo.delete_all(query)}
          else
            _ -> {:ok, {0, nil}}
          end
        end)

      result
    else
      _ -> {0, nil}
    end
  end

  # The outer command owns rollback when invoked in a transaction or Multi.
  defp transact(repo, fun) do
    if repo.in_transaction?(), do: fun.(), else: repo.transact(fun)
  end

  # Match SharedOwnership.write: target first, then branch (version bump), then edge.
  defp lock_ends(repo, contract, source, target, operation) do
    branch =
      from b in contract.source,
        where: b.id == type(^source, :binary_id),
        select: b.id,
        lock: "FOR NO KEY UPDATE"

    entity =
      from e in contract.target,
        where: e.id == type(^target, :binary_id),
        select: e.id,
        lock: "FOR UPDATE"

    cond do
      is_nil(repo.one(visible(entity, operation, contract.target_delete))) -> {:missing, :to_id}
      is_nil(repo.one(visible(branch, operation, contract.source_delete))) -> {:missing, :from_id}
      true -> :ok
    end
  end

  defp visible(query, :attach, :keep_on_soft_delete), do: where(query, [e], is_nil(e.deleted_at))
  defp visible(query, _, _), do: query

  def related?(repo \\ Repo, from_type, from_id, to_type, to_id) do
    with {:ok, _} <- Registry.fetch(from_type, to_type),
         {:ok, source} <- EntityRelation.uuid(from_id),
         {:ok, target} <- EntityRelation.uuid(to_id) do
      repo.exists?(edge(from_type, source, to_type, target))
    else
      _ -> false
    end
  end

  @doc "Ordered branch IDs for joining a staff record and its ownership snapshot in one read."
  def owners_query(target_type) do
    {:ok, _} = Registry.fetch("Branch", target_type)

    from er in pair("Branch", target_type),
      group_by: er.to_id,
      select: %{
        id: er.to_id,
        owner_ids:
          type(fragment("array_agg(? ORDER BY ?)", er.from_id, er.from_id), {:array, :binary_id})
      }
  end

  @doc "Distinct target IDs belonging to the given branches, as a composable query."
  def branch_targets_query(target_type, branch_ids) do
    {:ok, _} = Registry.fetch("Branch", target_type)

    from er in pair("Branch", target_type),
      where: er.from_id in ^branch_ids,
      select: er.to_id,
      distinct: true
  end

  def list_target_ids(repo \\ Repo, from_type, from_id, target_type) do
    with {:ok, _} <- Registry.fetch(from_type, target_type),
         {:ok, source} <- EntityRelation.uuid(from_id) do
      repo.all(
        from er in pair(from_type, target_type), where: er.from_id == ^source, select: er.to_id
      )
    else
      _ -> []
    end
  end

  def list_source_ids(repo \\ Repo, target_type, target_id, source_type) do
    with {:ok, _} <- Registry.fetch(source_type, target_type),
         {:ok, target} <- EntityRelation.uuid(target_id) do
      repo.all(
        from er in pair(source_type, target_type), where: er.to_id == ^target, select: er.from_id
      )
    else
      _ -> []
    end
  end

  defp pair(from_type, to_type) do
    from er in EntityRelation,
      where: er.from_entity_type == ^from_type and er.to_entity_type == ^to_type
  end

  defp edge(from_type, from_id, to_type, to_id) do
    from er in pair(from_type, to_type), where: er.from_id == ^from_id and er.to_id == ^to_id
  end
end
