defmodule Delivest.RelationsCatalogSeedTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  alias Delivest.{Repo, Relations}
  alias Delivest.Media.File, as: MediaFile
  alias Delivest.Net.Stock

  test "catalog seed replay retains the stored relation and payload" do
    branch = insert(:branch)
    product = insert(:product)
    payload = %{"source" => "existing", "nested" => %{"keep" => true}}

    assert {:ok, row} =
             Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id, payload)

    assert {:ok, ^row} = Relations.attach(Repo, branch.id, :product, product.id)
    assert Repo.reload!(row) == row
    assert Relations.targets(branch.id, :product) == [product.id]
  end

  test "catalog seed rejects a banner whose product belongs to another branch" do
    owner = insert(:branch)
    foreign = insert(:branch)
    product = insert_branch_product(owner.id)

    media =
      Repo.insert!(%MediaFile{
        bucket: "stocks",
        key: "stocks/#{Ecto.UUID.generate()}.jpg",
        original_name: "stock.jpg",
        mime_type: "image/jpeg",
        size: 1,
        context: :stock,
        owner_id: owner.id
      })

    stock =
      %Stock{}
      |> Stock.changeset(%{
        media_id: media.id,
        text: "Foreign",
        product_id: product.id,
        order: 1.0
      })
      |> Repo.insert!()

    assert {:error, :forbidden} = Relations.attach(Repo, foreign.id, :stock, stock.id)
    refute Relations.member?(foreign.id, :stock, stock.id)
  end
end
