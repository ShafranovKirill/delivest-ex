defmodule Delivest.Net.StaffCatalog do
  @moduledoc "Fresh, branch scoped catalog reads for staff pages."

  alias Delivest.Identity
  alias Delivest.Net.{BranchScope, Categories, Category, Product, Products, SharedOwnership}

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
         {:ok, _category} <- BranchScope.fetch(Category, branch_id, category_id) do
      Products.list_category_products(branch_id, category_id)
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
    with {:ok, record} <- BranchScope.fetch(schema, branch_id, id, opts) do
      snapshot = SharedOwnership.snapshot(record)
      if branch_id in snapshot.owner_snapshot, do: {:ok, snapshot}, else: {:error, :not_found}
    end
  end
end
