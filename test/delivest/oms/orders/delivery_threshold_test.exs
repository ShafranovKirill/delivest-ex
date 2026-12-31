defmodule Delivest.Oms.Orders.DeliveryThresholdTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{Delivery, Loyalty}
  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Oms.{Carts, Orders}

  setup do
    branch = insert(:branch)
    client = insert(:client)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]), branches: [branch])

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      loyalty: %LoyaltySettings{
        enabled: true,
        spend_enabled: true,
        shop_enabled: true,
        max_percent: 50
      }
    })

    {:ok, _} = Loyalty.adjust(staff, branch, client.id, 100, "delivery threshold")

    {:ok, _} =
      Delivery.update_settings(staff, branch.id, %{
        "mode" => "flat",
        "thresholds" => [
          %{"order_from" => 0, "price" => 1500},
          %{"order_from" => 15_000, "price" => 0}
        ]
      })

    {:ok, cart} = Carts.create_cart(%{branch_id: branch.id, session_id: Ecto.UUID.generate()})
    %{branch: branch, client: client, cart: cart}
  end

  test "spending 100 stars preserves free delivery for goods costing 200 rubles", ctx do
    product = insert_branch_product(ctx.branch.id, price: 20_000)
    {:ok, _, cart} = Carts.add_item(ctx.cart.id, product.id)

    assert cart.total_amount == 20_000
    assert {:ok, order} = place(ctx, cart, 100)

    assert %{delivery_amount: 0, total_amount: 10_000, points_spent: 100} = Repo.reload!(order)
    assert Loyalty.balance(ctx.client.id) == 0
  end

  test "preview and final snapshot agree after stars and delivery", ctx do
    product = insert_branch_product(ctx.branch.id, price: 20_000)
    {:ok, _, cart} = Carts.add_item(ctx.cart.id, product.id)

    assert cart.total_amount == 20_000
    assert {:ok, order} = place(ctx, cart, 100, 10_000)
    assert %{total_amount: 10_000, delivery_amount: 0, points_spent: 100} = Repo.reload!(order)
  end

  test "stale delivery amount rolls back without consuming cart or number", ctx do
    product = insert_branch_product(ctx.branch.id, price: 10_000)
    {:ok, _, cart} = Carts.add_item(ctx.cart.id, product.id)

    assert {:error, :confirmed_payment_total, :payment_amount_changed} =
             place(ctx, cart, 0, 10_000)

    refute Repo.get_by(Delivest.Oms.Order, cart_id: cart.id)
    assert {:ok, order} = place(ctx, cart, 0, 11_500)
    assert order.daily_number == 1
  end

  test "free delivery applies at the threshold before spending stars", ctx do
    product = insert_branch_product(ctx.branch.id, price: 15_000)
    {:ok, _, cart} = Carts.add_item(ctx.cart.id, product.id)

    assert {:ok, order} = place(ctx, cart, 50)
    assert %{delivery_amount: 0, total_amount: 10_000, points_spent: 50} = Repo.reload!(order)
    assert Loyalty.balance(ctx.client.id) == 50
  end

  test "promotions reduce the threshold base and reward items do not raise it", ctx do
    product = insert_branch_product(ctx.branch.id, price: 20_000)
    reward = insert_branch_product(ctx.branch.id, price: 9000, stars_price: 40)
    insert_promotion(ctx.branch.id, rules: "then discount 50.01 rub")
    {:ok, _, _} = Carts.add_item(ctx.cart.id, product.id)
    {:ok, _, cart} = Carts.add_star_item(ctx.cart.id, reward.id)

    assert cart.total_amount == 14_999
    assert {:ok, order} = place(ctx, cart, 60)

    assert %{delivery_amount: 1500, total_amount: 10_499, points_spent: 100} =
             Repo.reload!(order)

    assert Loyalty.balance(ctx.client.id) == 0
  end

  defp place(ctx, cart, stars, confirmed_total \\ nil) do
    attrs = %{
      "cart_id" => cart.id,
      "branch_id" => ctx.branch.id,
      "customer_phone" => ctx.client.phone,
      "payment_method" => "cash",
      "expected_total" => cart.total_amount,
      "spend_points" => stars,
      "confirmed_payment_total" => confirmed_total,
      "fulfillment_type" => "delivery",
      "address" => %{
        "street" => "Тестовая",
        "house" => "1",
        "latitude" => 55.5,
        "longitude" => 37.5
      }
    }

    Orders.create_order(attrs,
      authenticated_client_id: ctx.client.id,
      source: "app",
      confirmed_payment_total: confirmed_total
    )
  end
end
