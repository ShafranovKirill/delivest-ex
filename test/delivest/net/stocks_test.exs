defmodule Delivest.Net.StocksTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.{Media, Net, Repo, Relations}
  alias Delivest.Media.File
  alias Delivest.Net.Stock

  defp staff_with_permissions(permissions) do
    role = insert(:role, permissions: permissions)
    insert(:staff, role: role)
  end

  defp create_media_file(owner_id, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          bucket: "stocks",
          key: "stocks/#{Ecto.UUID.generate()}.jpg",
          original_name: "stock.jpg",
          mime_type: "image/jpeg",
          size: 42,
          context: :stock,
          owner_id: owner_id
        },
        attrs
      )

    {:ok, %File{} = file} = Media.create_file(attrs)
    file
  end

  defp insert_stock(attrs) do
    media = create_media_file(insert(:staff).id)

    stock_attrs =
      Map.merge(
        %{
          "media_id" => media.id,
          "text" => "Stock",
          "is_active" => true,
          "order" => 1.0
        },
        attrs
      )

    %Stock{}
    |> Stock.changeset(stock_attrs)
    |> Repo.insert!()
  end

  test "a stock can be attached, looked up in both directions and detached" do
    branch = insert(:branch)
    stock = insert_stock(%{})

    assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id)
    assert Relations.list_source_ids("Stock", stock.id, "Branch") == [branch.id]
    assert Relations.list_target_ids("Branch", branch.id, "Stock") == [stock.id]
    assert {1, nil} = Relations.delete_relation("Branch", branch.id, "Stock", stock.id)
    refute Relations.related?("Branch", branch.id, "Stock", stock.id)
    assert Repo.get!(Stock, stock.id).id == stock.id
  end

  describe "list_staff_stocks_for_branch/2" do
    test "returns active stocks ordered by order and includes inactive for authorized staff" do
      staff = staff_with_permissions(["stocks.read"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      first_media = create_media_file(staff.id)
      second_media = create_media_file(staff.id)
      inactive_media = create_media_file(staff.id)

      first_stock =
        insert_stock(%{"media_id" => first_media.id, "text" => "First", "order" => 2.0})

      second_stock =
        insert_stock(%{"media_id" => second_media.id, "text" => "Second", "order" => 1.0})

      inactive_stock =
        insert_stock(%{
          "media_id" => inactive_media.id,
          "text" => "Inactive",
          "order" => 3.0,
          "is_active" => false
        })

      for stock <- [first_stock, second_stock, inactive_stock] do
        assert {:ok, _relation} =
                 Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id, %{})
      end

      result = Net.list_staff_stocks_for_branch(staff, branch.id)
      assert Enum.map(result, & &1.id) == [second_stock.id, first_stock.id, inactive_stock.id]
    end

    test "returns {:error, :forbidden} when staff lacks read permission" do
      staff = staff_with_permissions(["other.permission"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:error, :forbidden} = Net.list_staff_stocks_for_branch(staff, branch.id)
    end
  end

  describe "list_stocks_for_branch/1" do
    test "a shared stock is visible in both branches without leaking a foreign stock" do
      first = insert(:branch)
      second = insert(:branch)
      shared = insert_stock(%{"text" => "Shared"})
      foreign = insert_stock(%{"text" => "Foreign"})

      for branch <- [first, second] do
        assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", shared.id)
      end

      assert {:ok, _} = Relations.create_relation(Repo, "Branch", second.id, "Stock", foreign.id)

      assert Enum.map(Net.list_stocks_for_branch(first.id), & &1.id) == [shared.id]

      assert Enum.sort(Enum.map(Net.list_stocks_for_branch(second.id), & &1.id)) ==
               Enum.sort([shared.id, foreign.id])
    end

    test "returns only active stocks ordered by order and caches them" do
      branch = insert(:branch)
      staff = staff_with_permissions(["stocks.read"])

      media1 = create_media_file(staff.id)
      media2 = create_media_file(staff.id)
      media3 = create_media_file(staff.id)

      first = insert_stock(%{"media_id" => media1.id, "text" => "Visible 1", "order" => 2.0})
      second = insert_stock(%{"media_id" => media2.id, "text" => "Visible 2", "order" => 1.0})

      inactive =
        insert_stock(%{
          "media_id" => media3.id,
          "text" => "Hidden",
          "order" => 0.5,
          "is_active" => false
        })

      for stock <- [first, second, inactive] do
        assert {:ok, _relation} =
                 Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id, %{})
      end

      assert [%Stock{}, %Stock{}] = result = Net.list_stocks_for_branch(branch.id)
      assert Enum.map(result, & &1.id) == [second.id, first.id]

      assert {:ok, cached} = Cachex.get(:stock_cache, branch.id)
      assert Enum.map(cached, & &1.id) == [second.id, first.id]
    end
  end

  describe "create_stock/3" do
    test "creates stock, assigns next order and links it to branch" do
      staff = staff_with_permissions(["stocks.create"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      media = create_media_file(staff.id)

      assert {:ok, %Stock{} = stock} =
               Net.create_stock(staff, branch.id, %{"media_id" => media.id, "text" => "New"})

      assert stock.text == "New"
      assert stock.order == 1.0
      assert stock.id in Relations.list_target_ids("Branch", branch.id, "Stock")
    end

    test "returns {:error, :forbidden} without permission" do
      staff = staff_with_permissions([])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      media = create_media_file(insert(:staff).id)

      assert {:error, :forbidden} =
               Net.create_stock(staff, branch.id, %{"media_id" => media.id, "text" => "Nope"})
    end

    test "returns validation errors when media_id is missing" do
      staff = staff_with_permissions(["stocks.create"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:error, changeset} =
               Net.create_stock(staff, branch.id, %{"text" => "Missing media"})

      assert "can't be blank" in errors_on(changeset).media_id
    end
  end

  describe "update_stock/3" do
    test "updates stock when permitted" do
      staff = staff_with_permissions(["stocks.update"])
      stock = insert_stock(%{"text" => "Old"})
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:ok, _relation} =
               Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id, %{})

      assert {:ok, %Stock{} = updated} =
               Net.update_stock(staff, stock, %{"text" => "Updated"})

      assert updated.text == "Updated"
    end

    test "returns {:error, :forbidden} without permission" do
      staff = staff_with_permissions([])
      stock = insert_stock(%{"text" => "Old"})

      assert {:error, :forbidden} = Net.update_stock(staff, stock, %{"text" => "Updated"})
    end
  end

  describe "update_stock_order/4" do
    test "calculates order based on neighbors" do
      staff = staff_with_permissions(["stocks.update"])
      stock = insert_stock(%{"order" => 2.0})
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:ok, _relation} =
               Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id, %{})

      first = insert_stock(%{"order" => 1.0})
      last = insert_stock(%{"order" => 3.0})
      foreign = insert_stock(%{"order" => 4.0})

      for row <- [first, last] do
        {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", row.id)
      end

      assert {:error, _} = Net.update_stock_order(staff, stock, branch.id, {first.id, foreign.id})
      assert {:error, _} = Net.update_stock_order(staff, stock, branch.id, {nil, last.id})
      assert {:error, _} = Net.update_stock_order(staff, stock, insert(:branch).id, {nil, nil})

      assert {:ok, %Stock{} = updated} =
               Net.update_stock_order(staff, stock, branch.id, {first.id, last.id})

      assert updated.order == 2.0
    end

    test "returns {:error, :forbidden} without permission" do
      staff = staff_with_permissions([])
      stock = insert_stock(%{"order" => 2.0})

      assert {:error, :forbidden} =
               Net.update_stock_order(staff, stock, insert(:branch).id, {nil, nil})
    end
  end

  describe "delete_stock/2" do
    test "deletes stock when permitted" do
      staff = staff_with_permissions(["stocks.delete"])
      stock = insert_stock(%{"text" => "Delete me"})
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:ok, _relation} =
               Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id, %{})

      assert {:ok, %Stock{} = deleted} = Net.delete_stock(staff, stock)
      assert deleted.id == stock.id
      assert Repo.get(Stock, stock.id) == nil
      refute Relations.related?("Branch", branch.id, "Stock", stock.id)
    end

    test "archived owner blocks deletion while an unowned stock remains admin manageable" do
      branch = insert(:branch)
      archived = insert_stock(%{})
      {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", archived.id)
      branch |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second)) |> Repo.update!()

      admin = staff_with_permissions(["admin"])
      assert {:error, :forbidden} = Net.delete_stock(admin, archived)
      assert Repo.get!(Stock, archived.id)

      unowned = insert_stock(%{})
      assert {:ok, _} = Net.delete_stock(admin, unowned)
    end

    test "outer rollback restores a shared stock and every ownership edge" do
      branches = for _ <- 1..2, do: insert(:branch)
      stock = insert_stock(%{})
      admin = staff_with_permissions(["admin"])

      for branch <- branches do
        {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id)
      end

      assert {:error, :cancelled} =
               Repo.transaction(fn ->
                 assert {:ok, _} = Net.delete_stock(admin, stock)
                 Repo.rollback(:cancelled)
               end)

      assert Repo.get!(Stock, stock.id)
      assert Enum.all?(branches, &Relations.related?("Branch", &1.id, "Stock", stock.id))
    end

    test "returns {:error, :forbidden} without permission" do
      staff = staff_with_permissions([])
      stock = insert_stock(%{"text" => "Delete me"})

      assert {:error, :forbidden} = Net.delete_stock(staff, stock)
    end
  end

  test "all owners are required for writes, including delete and reordering" do
    a = insert(:branch)
    b = insert(:branch)
    stock = insert_stock(%{})

    for owner <- [a, b] do
      {:ok, _} = Relations.create_relation(Repo, "Branch", owner.id, "Stock", stock.id)
      Cachex.put(:stock_cache, owner.id, [:unchanged])
    end

    permissions = ~w(stocks.read stocks.update stocks.delete)

    for grants <- [[], [a], [b]] do
      staff = staff_with_permissions(permissions)
      for owner <- grants, do: insert(:staff_branch, staff: staff, branch: owner)
      assert {:error, :forbidden} = Net.update_stock(staff, stock, %{"text" => "Denied"})
      assert {:error, :forbidden} = Net.update_stock_order(staff, stock, a.id, {nil, nil})
      assert {:error, :forbidden} = Net.delete_stock(staff, stock)
    end

    for owner <- [a, b], do: assert({:ok, [:unchanged]} == Cachex.get(:stock_cache, owner.id))
    assert Repo.reload!(stock).text == stock.text

    staff = staff_with_permissions(permissions)
    insert(:staff_branch, staff: staff, branch: a)
    grant = insert(:staff_branch, staff: staff, branch: b)
    [snapshot] = Net.list_staff_stocks_for_branch(staff, a.id)

    assert {:ok, updated} =
             Net.update_stock(staff, snapshot, %{"text" => "Allowed", "order" => 55})

    assert updated.order == stock.order
    assert updated.text == "Allowed"
    for owner <- [a, b], do: assert({:ok, nil} == Cachex.get(:stock_cache, owner.id))
    assert {:error, :conflict} = Net.delete_stock(staff, snapshot)
    stale_staff = Repo.preload(staff, :branches, force: true)
    Repo.delete!(grant)
    assert {:error, :forbidden} = Net.delete_stock(stale_staff, updated)
    assert {:ok, _} = Net.delete_stock(staff_with_permissions(["admin"]), updated)
  end

  test "a new product link requires product and category visibility for every owner" do
    staff = staff_with_permissions(["admin"])
    a = insert(:branch)
    b = insert(:branch)
    stock = insert_stock(%{})
    category = insert(:category)
    product = insert_branch_product(a.id, category_id: category.id)
    {:ok, _} = Relations.create_relation(Repo, "Branch", a.id, "Category", category.id)
    {:ok, _} = Relations.create_relation(Repo, "Branch", a.id, "Stock", stock.id)
    [snapshot] = Net.list_staff_stocks_for_branch(staff, a.id)
    {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Stock", stock.id)
    assert {:error, :conflict} = Net.update_stock(staff, snapshot, %{"text" => "stale"})
    attrs = %{"product_id" => product.id}

    assert {:error, %Ecto.Changeset{}} =
             Net.create_stock(staff, b.id, Map.put(attrs, "media_id", stock.media_id))

    assert {:error, %Ecto.Changeset{}} = Net.update_stock(staff, stock, attrs)
    {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Product", product.id)
    assert {:error, %Ecto.Changeset{}} = Net.update_stock(staff, stock, attrs)
    assert Repo.reload!(stock).product_id == nil
    {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Category", category.id)
    assert {:ok, linked} = Net.update_stock(staff, stock, attrs)
    assert linked.product_id == product.id
  end

  test "an unrelated edit preserves a legacy link without exposing the product" do
    branch = insert(:branch)
    foreign = insert_branch_product(insert(:branch).id)
    stock = insert_stock(%{"product_id" => foreign.id})
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", stock.id)
    admin = staff_with_permissions(["admin"])
    [snapshot] = Net.list_staff_stocks_for_branch(admin, branch.id)
    assert is_nil(snapshot.product)
    assert {:ok, saved} = Net.update_stock(admin, snapshot, %{"text" => "Revised"})
    assert saved.product_id == foreign.id
    assert {:ok, cleared} = Net.update_stock(admin, saved, %{"product_id" => ""})
    assert is_nil(cleared.product_id)
  end

  test "outer rollback keeps the committed cache and admin can repair unowned banners" do
    stock = insert_stock(%{})
    staff = staff_with_permissions(["admin"])
    assert {:ok, updated} = Net.update_stock(staff, stock, %{"text" => "Repair"})
    branch = insert(:branch)
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Stock", updated.id)
    Cachex.put(:stock_cache, branch.id, [:unchanged])

    assert {:error, :undo} =
             Repo.transaction(fn ->
               assert {:ok, _} =
                        Net.update_stock(staff, Repo.reload!(stock), %{"text" => "Transient"})

               Repo.rollback(:undo)
             end)

    assert {:ok, [:unchanged]} = Cachex.get(:stock_cache, branch.id)
    assert Repo.reload!(stock).text == "Repair"
  end
end
