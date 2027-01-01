defmodule Delivest.Net.BranchScopeRelixTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Net.{BranchScope, Product, StaffCatalog}
  alias Delivest.Relations

  test "card fetch uses one SQL statement and keeps branch and deletion checks" do
    branch = insert(:branch)
    other = insert(:branch)
    product = insert(:product)
    deleted = insert(:product)

    for row <- [product, deleted] do
      assert {:ok, _} = Relations.attach(Repo, branch.id, :product, row.id)
    end

    deleted
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
    |> Repo.update!()

    handler = {__MODULE__, make_ref()}
    :ok = :telemetry.attach(handler, [:delivest, :repo, :query], &__MODULE__.capture/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, fetched} = BranchScope.fetch(Product, branch.id, product.id)
    assert fetched.id == product.id
    assert_receive {:sql, _}
    refute_receive {:sql, _}

    assert {:error, :not_found} = BranchScope.fetch(Product, other.id, product.id)
    assert {:error, :not_found} = BranchScope.fetch(Product, branch.id, deleted.id)
    assert {:error, :not_found} = BranchScope.fetch(Product, branch.id, "bad-id")
    assert {:error, :not_found} = BranchScope.fetch(Product, "bad-id", product.id)
  end

  test "category products require an existing owned category" do
    branch = insert(:branch)
    other = insert(:branch)
    category = insert(:category)
    product = insert(:product, category: category)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

    assert {:ok, _} = Relations.attach(Repo, branch.id, :category, category.id)
    assert {:ok, _} = Relations.attach(Repo, branch.id, :product, product.id)

    assert [%Product{id: id}] = StaffCatalog.category_products(staff, branch.id, category.id)
    assert id == product.id
    assert [] == StaffCatalog.category_products(staff, other.id, category.id)
    assert [] == StaffCatalog.category_products(staff, branch.id, "bad-id")
  end

  def capture(_event, _measurements, %{query: query}, receiver) do
    if self() == receiver, do: send(receiver, {:sql, query})
  end
end
