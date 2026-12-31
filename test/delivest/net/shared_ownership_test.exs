defmodule Delivest.Net.SharedOwnershipTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Net.{SharedOwnership, StaffCatalog}
  alias Delivest.Relations

  test "branches_by_id returns sorted owners and an empty list for an orphan" do
    first = insert(:branch)
    second = insert(:branch)
    shared = insert(:product)
    orphan = insert(:product)

    for branch <- [second, first] do
      assert {:ok, _} =
               Relations.create_relation(Repo, "Branch", branch.id, "Product", shared.id)
    end

    assert SharedOwnership.branches_by_id("Product", [shared.id, orphan.id]) == %{
             shared.id => Enum.sort([first.id, second.id]),
             orphan.id => []
           }
  end

  test "branches_by_id retains complete groups across more than 256 sources" do
    branch = insert(:branch)
    product = insert(:product)
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)

    ids = [product.id | Enum.map(1..256, fn _ -> Ecto.UUID.generate() end)]
    owners = SharedOwnership.branches_by_id("Product", ids)

    assert map_size(owners) == 257
    assert owners[product.id] == [branch.id]
    assert Enum.all?(tl(ids), &(owners[&1] == []))
  end

  test "invalid owner source fails instead of appearing unowned" do
    assert_raise ArgumentError, fn ->
      SharedOwnership.branches_by_id("Product", ["invalid-id"])
    end
  end

  test "staff form retains both owners of a shared product" do
    first = insert(:branch)
    second = insert(:branch)
    product = insert_branch_product(first.id)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

    assert {:ok, _} = Relations.create_relation(Repo, "Branch", second.id, "Product", product.id)
    assert {:ok, loaded} = StaffCatalog.product(staff, first.id, product.id)
    assert loaded.owner_snapshot == Enum.sort([first.id, second.id])
  end
end
