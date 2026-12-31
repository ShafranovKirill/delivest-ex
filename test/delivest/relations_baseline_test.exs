defmodule Delivest.RelationsBaselineTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.{Media, Relations}
  alias Delivest.Media.File
  alias Delivest.Net.Stock

  @types ["Product", "Category", "Stock"]

  test "the independent ownership matrix agrees in both directions for every target type" do
    a = insert(:branch)
    b = insert(:branch)
    archived = insert(:branch)
    shared_id = Ecto.UUID.generate()
    collision_id = Ecto.UUID.generate()

    fixtures =
      Map.new(@types, fn type ->
        targets = %{
          a: target(type),
          b: target(type),
          shared: target(type, shared_id),
          collision: target(type, collision_id),
          empty: target(type),
          archived: target(type)
        }

        for {branch, keys} <- [
              {a, [:a, :shared]},
              {b, [:b, :shared]},
              {archived, [:archived]}
            ],
            key <- keys do
          assert {:ok, _} =
                   Relations.create_relation(Repo, "Branch", branch.id, type, targets[key].id)
        end

        {type, targets}
      end)

    # A UUID shared by different target types must never merge their rows.
    for {type, branch} <- Enum.zip(@types, [a, b, archived]) do
      assert {:ok, _} =
               Relations.create_relation(Repo, "Branch", branch.id, type, collision_id)
    end

    archived
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
    |> Repo.update!()

    for type <- @types do
      targets = Map.fetch!(fixtures, type)

      collision_owner =
        case type do
          "Product" -> a.id
          "Category" -> b.id
          "Stock" -> archived.id
        end

      expected_owners = %{
        targets.a.id => [a.id],
        targets.b.id => [b.id],
        targets.shared.id => Enum.sort([a.id, b.id]),
        targets.collision.id => [collision_owner],
        targets.empty.id => [],
        targets.archived.id => [archived.id]
      }

      for {target_id, owners} <- expected_owners do
        assert Enum.sort(Relations.list_source_ids(type, target_id, "Branch")) == owners

        for branch <- [a, b, archived] do
          assert Relations.related?("Branch", branch.id, type, target_id) ==
                   branch.id in owners
        end
      end

      assert Enum.sort(Relations.list_target_ids("Branch", a.id, type)) ==
               Enum.sort(
                 [targets.a.id, targets.shared.id] ++
                   if(type == "Product", do: [collision_id], else: [])
               )

      assert Enum.sort(Relations.list_target_ids("Branch", b.id, type)) ==
               Enum.sort(
                 [targets.b.id, targets.shared.id] ++
                   if(type == "Category", do: [collision_id], else: [])
               )

      assert Enum.sort(Relations.list_target_ids("Branch", archived.id, type)) ==
               Enum.sort(
                 [targets.archived.id] ++ if(type == "Stock", do: [collision_id], else: [])
               )

      refute Relations.list_source_ids(type, targets.shared.id, "Branch") == [a.id]
    end

    for {type, branch} <- Enum.zip(@types, [a, b, archived]) do
      assert Relations.list_source_ids(type, collision_id, "Branch") == [branch.id]
    end
  end

  defp target(type), do: target(type, nil)

  defp target("Product", id),
    do: insert(:product, if(id, do: [id: id], else: []))

  defp target("Category", id),
    do: insert(:category, if(id, do: [id: id], else: []))

  defp target("Stock", id) do
    {:ok, %File{} = media} =
      Media.create_file(%{
        bucket: "stocks",
        key: "stocks/#{Ecto.UUID.generate()}.jpg",
        original_name: "stock.jpg",
        mime_type: "image/jpeg",
        size: 42,
        context: :stock,
        owner_id: insert(:staff).id
      })

    %Stock{id: id, media_id: media.id, text: "Baseline stock"} |> Repo.insert!()
  end
end
