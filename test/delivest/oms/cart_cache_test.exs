defmodule Delivest.Oms.CartCacheTest do
  # These assertions inspect raw entries in a cache shared across the suite.
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Oms.{CartView, Carts}

  test "a delayed old cache fill cannot restore an outdated product price" do
    branch = insert(:branch)
    product = insert_branch_product(branch.id, price: 100)
    {:ok, cart} = Carts.create_cart(%{session_id: "stale-fill", branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id)
    {:ok, %CartView{} = old_view} = Cachex.get(:cart_cache, cart.id)

    product |> Ecto.Changeset.change(price: 250) |> Repo.update!()
    Delivest.Net.Catalogs.clear_menu_cache(branch.id)
    Cachex.put(:cart_cache, cart.id, old_view)

    assert %CartView{total_amount: 250} = Carts.get_cart_by_id(cart.id)
  end

  test "promotion invalidation rebuilds its branch without clearing another cart" do
    first = insert(:branch)
    second = insert(:branch)
    {:ok, first_cart} = Carts.create_cart(%{session_id: "promo-first", branch_id: first.id})
    {:ok, second_cart} = Carts.create_cart(%{session_id: "promo-second", branch_id: second.id})
    {:ok, %CartView{} = first_cached} = Cachex.get(:cart_cache, first_cart.id)
    {:ok, %CartView{} = second_cached} = Cachex.get(:cart_cache, second_cart.id)

    Delivest.Promo.Catalog.invalidate(first.id)

    assert Cachex.get(:cart_cache, second_cart.id) == {:ok, %CartView{} = second_cached}
    assert %CartView{} = rebuilt = Carts.get_cart_by_id(first_cart.id)
    assert rebuilt.catalog_version > first_cached.catalog_version
  end

  test "shared modifier updates rebuild the affected cart without evicting an unrelated view" do
    branch = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    product = insert_branch_product(branch.id, price: 100)

    assert {:ok, group} =
             Delivest.Net.Modifiers.save_group(staff, %Delivest.Net.ModifierGroup{}, %{
               name: "Extras"
             })

    assert {:ok, modifier} =
             Delivest.Net.Modifiers.save_modifier(
               staff,
               %Delivest.Net.Modifier{group_id: group.id},
               %{
                 name: "Sauce",
                 price: 50
               }
             )

    assert {:ok, _} = Delivest.Net.Modifiers.attach(staff, product.id, [group.id])
    assert {:ok, cart} = Carts.create_cart(%{session_id: "modifier-first", branch_id: branch.id})

    assert {:ok, other_cart} =
             Carts.create_cart(%{session_id: "modifier-other", branch_id: other.id})

    assert {:ok, _, %{total_amount: 150} = priced} =
             Carts.add_item(cart.id, product.id, 1, [modifier.id])

    assert {:ok, other_snapshot} = Cachex.get(:cart_cache, other_cart.id)

    assert {:ok, _} = Delivest.Net.Modifiers.save_modifier(staff, modifier, %{price: 75})

    assert %CartView{total_amount: 175} = rebuilt = Carts.get_cart_by_id(cart.id)
    assert rebuilt.catalog_version > priced.catalog_version
    assert {:ok, ^other_snapshot} = Cachex.get(:cart_cache, other_cart.id)
    assert Carts.get_cart_by_id(other_cart.id).catalog_version == other_snapshot.catalog_version
  end

  test "retagging metadata invalidates the branch catalog using the tag" do
    alias Delivest.Identity.Branch
    alias Delivest.Net.ProductTags

    branch = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    assert {:ok, tag} = ProductTags.create_tag(staff, %{name: "Seasonal", icon: "leaf"})
    insert_branch_product(branch.id, tags: [tag.id])

    before = Repo.get!(Branch, branch.id).catalog_version
    other_version = Repo.get!(Branch, other.id).catalog_version

    assert {:ok, tag} = ProductTags.update_tag(staff, tag, %{name: "Local"})
    assert Repo.get!(Branch, branch.id).catalog_version == before + 1
    assert Repo.get!(Branch, other.id).catalog_version == other_version

    assert {:ok, _} = ProductTags.delete_tag(staff, tag)
    assert Repo.get!(Branch, branch.id).catalog_version == before + 2
    assert Repo.get!(Branch, other.id).catalog_version == other_version
  end
end
