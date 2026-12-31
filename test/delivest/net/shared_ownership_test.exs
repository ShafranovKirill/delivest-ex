defmodule Delivest.Net.SharedOwnershipTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Net.SharedOwnership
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
end
