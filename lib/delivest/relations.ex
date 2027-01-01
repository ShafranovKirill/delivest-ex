defmodule Delivest.Relations do
  @moduledoc """
  Storage operations for catalog ownership. Reads include retained relations
  of archived entities. The caller checks access and current visibility.
  """

  alias Delivest.Relations.{
    EntityRelation,
    EntityRelations,
    Context,
    Links,
    Ownership,
    Query,
    Reads,
    Registry
  }

  alias Delivest.Repo

  defdelegate owners_query(target_type), to: Query
  defdelegate branch_targets_query(target_type, branch_ids), to: Query
  defdelegate branch_membership_query(target_type, branch_id), to: Query
  defdelegate edges(target_type), to: Query
  defdelegate owners_by_id(target_type, ids), to: Query
  defdelegate uuid(id), to: EntityRelation
  defdelegate target_type(table), to: Registry
  defdelegate valid_owner_snapshot?(type_string, target_uuid, owner_ids), to: Ownership
  defdelegate covers?(repo, type_string, branch_ids, target_ids), to: Query

  defdelegate insert_and_attach(changeset, repo, staff, branch_id, key),
    to: Delivest.Relations.Creator

  defdelegate demo_product_edges(repo, branch_id, ids),
    to: Delivest.Relations.Demo,
    as: :product_edges

  defdelegate link_query(key), to: Links, as: :query
  defdelegate link_sql(key), to: Links, as: :sql
  defdelegate link_attach!(repo, key, source_id, target_ids), to: Links, as: :attach!
  defdelegate link_detach!(repo, key, source_id, target_ids), to: Links, as: :detach!
  defdelegate link_replace!(repo, key, source_id, target_ids), to: Links, as: :replace!
  defdelegate popular_lock!(repo, branch_id), to: Links
  defdelegate popular_reorder_entries!(repo, branch_id, ids, expected, check!), to: Links
  defdelegate popular_reorder!(repo, branch_id, product_ids), to: Links
  defdelegate popular_add!(repo, product_id, branch_id, position), to: Links
  defdelegate popular_remove!(repo, product_id, branch_id), to: Links
  defdelegate popular_replace!(repo, branch_id, product_ids), to: Links
  defdelegate popular_reorder!(repo, product_id, branch_id, position), to: Links

  @doc "Attach a catalog entity to a branch without replacing existing payload."
  def attach(repo, branch_id, type, id) do
    pair = Ownership.pair(catalog_type!(type))

    Ownership.command(Context.catalog(repo), %{
      key: pair.forward,
      from: branch_id,
      to: id,
      action: {:attach, :preserve}
    })
  end

  @doc "Return the branch's target IDs for a catalog type."
  def targets(branch_id, type), do: targets(Repo, branch_id, type)

  def targets(repo, branch_id, type),
    do: list_target_ids(repo, "Branch", branch_id, catalog_type!(type))

  def targets_query(branch_id, type),
    do: Query.branch_membership_query(catalog_type!(type), branch_id)

  @doc "Test branch membership of a catalog entity."
  def member?(branch_id, type, id), do: member?(Repo, branch_id, type, id)

  def member?(repo, branch_id, type, id),
    do: related?(repo, "Branch", branch_id, catalog_type!(type), id)

  defp catalog_type!(:product), do: "Product"
  defp catalog_type!(:category), do: "Category"
  defp catalog_type!(:stock), do: "Stock"

  @doc "Execute a protected catalog ownership command in the caller's repository."
  defdelegate command(context, intent), to: Ownership

  @doc "Attach, retaining metadata on an existing relation."
  defdelegate create_relation(repo, from_type, from_id, to_type, to_id), to: EntityRelations

  @doc "Attach and explicitly replace metadata with a JSON object, including an empty one."
  defdelegate create_relation(repo, from_type, from_id, to_type, to_id, payload),
    to: EntityRelations

  defdelegate delete_relation(from_type, from_id, to_type, to_id), to: EntityRelations
  defdelegate delete_relation(repo, from_type, from_id, to_type, to_id), to: EntityRelations

  def list_target_ids(from_type, from_id, target_type),
    do: list_target_ids(Repo, from_type, from_id, target_type)

  def list_target_ids(repo, "Branch", from_id, target_type) do
    case pair(target_type, from_id) do
      {:ok, pair, source} ->
        unwrap_group(Reads.grouped(repo, {:ownership, pair.forward}, [source]), {:branch, source})

      :error ->
        []
    end
  end

  def list_target_ids(_, _, _, _), do: []

  def list_source_ids(target_type, target_id, source_type),
    do: list_source_ids(Repo, target_type, target_id, source_type)

  def list_source_ids(repo, target_type, target_id, "Branch") do
    case pair(target_type, target_id) do
      {:ok, pair, source} ->
        unwrap_group(
          Reads.grouped(repo, {:ownership, pair.reverse}, [source]),
          {pair.type, source}
        )

      :error ->
        []
    end
  end

  def list_source_ids(_, _, _, _), do: []

  def related?(from_type, from_id, to_type, to_id),
    do: related?(Repo, from_type, from_id, to_type, to_id)

  def related?(repo, "Branch", from_id, to_type, to_id) do
    with {:ok, pair, source} <- pair(to_type, from_id),
         {:ok, target} <- EntityRelation.uuid(to_id) do
      case Reads.exists(repo, {:ownership, pair.forward}, source, target) do
        {:ok, value} -> value
        {:error, reason} -> raise "ownership read failed: #{inspect(reason)}"
      end
    else
      _ -> false
    end
  end

  def related?(_, _, _, _, _), do: false

  defp pair(target_type, id) do
    with pair when not is_nil(pair) <- Ownership.pair(target_type),
         {:ok, source} <- EntityRelation.uuid(id) do
      {:ok, pair, source}
    else
      _ -> :error
    end
  end

  defp unwrap_group({:ok, groups}, source), do: Enum.map(Map.fetch!(groups, source), &elem(&1, 1))
  defp unwrap_group({:error, reason}, _), do: raise("ownership read failed: #{inspect(reason)}")
end
