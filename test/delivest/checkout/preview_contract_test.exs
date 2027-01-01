defmodule Delivest.Checkout.PreviewContractTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Checkout.Preview
  alias Delivest.Cart.Commands
  alias Delivest.Loyalty.Redeem
  alias Delivest.Oms.{Cart, CartView}
  alias Delivest.Promo.Result

  test "preview never exposes another session's cart" do
    branch = insert(:branch, is_active: true)
    cart = Repo.insert!(%Cart{branch_id: branch.id, session_id: Ecto.UUID.generate()})

    assert {:error, :cart_not_found} =
             Preview.for_session(cart.id, Ecto.UUID.generate(), nil, %{
               "fulfillment_type" => "pickup"
             })
  end

  test "guest session cart previews its current amount and revision" do
    branch = insert(:branch, is_active: true)
    product = insert_branch_product(branch.id, price: 10_000)
    session_id = Ecto.UUID.generate()

    assert {:ok, cart} =
             Commands.session_cart(
               [session_id: session_id, branch_id: branch.id],
               nil,
               :create,
               []
             )

    assert {:ok, _item, updated} =
             Commands.add_item_for_session(cart.id, product.id, 2, nil, session_id, [])

    assert {:ok, preview} =
             Preview.for_session(cart.id, session_id, nil, %{
               "branch_id" => branch.id,
               "fulfillment_type" => "pickup",
               "spend_points" => false
             })

    assert preview.status == :ok
    assert preview.cart_revision == updated.revision
    assert preview.goods_total == 20_000
    assert preview.allowed_points == 0
    assert preview.applied_points == 0
    assert preview.delivery.price == 0
    assert preview.total == 20_000
  end

  test "public session cart never selects a staff cart through caller options" do
    branch = insert(:branch, is_active: true)
    staff = insert(:staff)
    staff_cart = Repo.insert!(%Cart{branch_id: branch.id, staff_id: staff.id})

    assert {:error, :cart_not_found} =
             Commands.session_cart(
               [staff_id: staff.id, branch_id: branch.id],
               nil,
               :create,
               []
             )

    session_id = Ecto.UUID.generate()
    forged_client_id = Ecto.UUID.generate()

    assert {:ok, guest_cart} =
             Commands.session_cart(
               [
                 session_id: session_id,
                 staff_id: staff.id,
                 client_id: forged_client_id,
                 branch_id: branch.id
               ],
               nil,
               :create,
               client_id: forged_client_id
             )

    assert guest_cart.id != staff_cart.id
    assert guest_cart.session_id == session_id
    assert guest_cart.staff_id == nil
    assert guest_cart.client_id == nil
    assert Repo.get!(Cart, staff_cart.id).session_id == nil
  end

  test "redeemable points reserve the cost of star products" do
    product_id = Ecto.UUID.generate()
    cart = %CartView{items: [%{product_id: product_id, quantity: 1, stars: true}]}
    products = %{product_id => %{stars_price: 7}}
    result = %Result{total: 1_000}

    assert Redeem.max_after_rewards(result, %{max_percent: 50}, 10, cart, products) == 3
    assert Redeem.max_after_rewards(result, %{max_percent: 50}, 7, cart, products) == 0
  end
end
