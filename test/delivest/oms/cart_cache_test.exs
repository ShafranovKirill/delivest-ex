defmodule Delivest.Oms.CartCacheTest do
  # The process-wide cache can be cleared by catalogue writers in other tests.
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
end
