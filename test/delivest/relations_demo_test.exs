defmodule Delivest.RelationsDemoTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  alias Delivest.Net
  alias Delivest.Relations
  alias Delivest.Relations.Demo

  defmodule TrackingRepo do
    def all(query) do
      send(self(), :ownership_query)
      Delivest.Repo.all(query)
    end

    defdelegate exists?(query), to: Delivest.Repo
  end

  test "backup preserves complete source rows and active product join is scoped to a branch" do
    branch = insert(:branch)
    other = insert(:branch)
    mine = insert_branch_product(branch.id)
    foreign = insert_branch_product(other.id)
    category = insert(:category)

    {:ok, _} =
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id, %{
        "keep" => true
      })

    rows = Demo.backup_rows(Repo, [branch.id])
    assert Enum.sort(Enum.map(rows, & &1.to_id)) == Enum.sort([mine.id, category.id])
    assert Enum.find(rows, &(&1.to_id == category.id)).payload == %{"keep" => true}
    assert Enum.all?(rows, &(&1.id && &1.inserted_at))

    assert Enum.map(Net.demo_active_products(Repo, branch.id, [mine.id, foreign.id]), & &1.id) ==
             [
               mine.id
             ]

    assert Enum.map(Net.demo_active_products(TrackingRepo, branch.id, [mine.id]), & &1.id) == [
             mine.id
           ]

    assert_received :ownership_query
    refute_received :ownership_query
  end

  test "invalid owner IDs fail before querying" do
    assert_raise ArgumentError, fn -> Demo.backup_rows(Repo, ["invalid"]) end
  end
end
