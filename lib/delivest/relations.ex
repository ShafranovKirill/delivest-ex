defmodule Delivest.Relations do
  @moduledoc """
  Storage operations for catalog ownership. Reads include retained relations
  of archived entities. The caller checks access and current visibility.
  """

  alias Delivest.Relations.{EntityRelation, EntityRelations, Registry}

  defdelegate owners_query(target_type), to: EntityRelations
  defdelegate branch_targets_query(target_type, branch_ids), to: EntityRelations
  defdelegate uuid(id), to: EntityRelation
  defdelegate target_type(table), to: Registry

  @doc "Attach, retaining metadata on an existing relation."
  defdelegate create_relation(repo, from_type, from_id, to_type, to_id), to: EntityRelations

  @doc "Attach and explicitly replace metadata with a JSON object, including an empty one."
  defdelegate create_relation(repo, from_type, from_id, to_type, to_id, payload),
    to: EntityRelations

  defdelegate delete_relation(from_type, from_id, to_type, to_id), to: EntityRelations
  defdelegate delete_relation(repo, from_type, from_id, to_type, to_id), to: EntityRelations
  defdelegate list_target_ids(from_type, from_id, target_type), to: EntityRelations
  defdelegate list_target_ids(repo, from_type, from_id, target_type), to: EntityRelations
  defdelegate related?(from_type, from_id, to_type, to_id), to: EntityRelations
  defdelegate related?(repo, from_type, from_id, to_type, to_id), to: EntityRelations
  defdelegate list_source_ids(target_type, target_id, source_type), to: EntityRelations
  defdelegate list_source_ids(repo, target_type, target_id, source_type), to: EntityRelations
end
