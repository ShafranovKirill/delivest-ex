defmodule Delivest.Net.StaffCatalog do
  @moduledoc "Fresh, branch scoped catalog reads for staff pages."

  import Ecto.Query

  alias Delivest.{Relations, Repo}
  alias Delivest.Identity
  alias Delivest.Net.{BranchScope, Categories, Category, Product, Products}

  def authorized?(staff, branch_id, permission) do
    Identity.authorize(Identity.fresh_staff(staff), permission, branch_id) == :ok
  end

  def category_options(staff, branch_id) do
    if authorized?(staff, branch_id, "products.read"),
      do: Categories.list_branch_categories(branch_id),
      else: []
  end

  def category_products(staff, branch_id, category_id) do
    with true <- authorized?(staff, branch_id, "categories.read"),
         {:ok, branch_uuid} <- Relations.uuid(branch_id),
         {:ok, uuid} <- Relations.uuid(category_id),
         true <-
           Category
           |> where([c], c.id == ^uuid)
           |> where(
             [c],
             c.id in subquery(Relations.branch_membership_query("Category", branch_uuid))
           )
           |> Repo.exists?() do
      Products.list_category_products(branch_uuid, uuid)
    else
      _ -> []
    end
  end

  def product(staff, branch_id, id, opts \\ []) do
    if authorized?(staff, branch_id, "products.read"),
      do: scoped_snapshot(Product, branch_id, id, opts),
      else: {:error, :forbidden}
  end

  def category(staff, branch_id, id) do
    if authorized?(staff, branch_id, "categories.read"),
      do: scoped_snapshot(Category, branch_id, id, []),
      else: {:error, :forbidden}
  end

  defp scoped_snapshot(schema, branch_id, id, opts) do
    with {:ok, branch_uuid} <- Relations.uuid(branch_id),
         {:ok, uuid} <- Relations.uuid(id),
         {:ok, type} <- Relations.target_type(schema.__schema__(:source)),
         record when not is_nil(record) <-
           scoped_query(schema, type, branch_uuid, uuid) |> Repo.one(),
         true <- branch_id in record.owner_snapshot,
         true <- Relations.valid_owner_snapshot?(type, uuid, record.owner_snapshot) do
      {:ok,
       Repo.preload(
         record,
         BranchScope.preloads(schema, branch_id, Keyword.get(opts, :preload, []))
       )}
    else
      _ -> {:error, :not_found}
    end
  end

  defp scoped_query(schema, type, branch_id, id) do
    query =
      from(row in schema,
        join: owners in subquery(Relations.owners_query(type)),
        on: owners.id == row.id,
        where: row.id == ^id and type(^branch_id, :binary_id) in owners.owner_ids,
        select: %{row | owner_snapshot: owners.owner_ids}
      )

    if schema == Product, do: where(query, [row], is_nil(row.deleted_at)), else: query
  end
end
