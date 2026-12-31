defmodule Delivest.Oms.PricingSnapshotTest do
  use ExUnit.Case, async: true

  alias Delivest.Oms.{CartView, PricingSnapshot}
  alias Delivest.Promo.{Line, Result}

  test "records owner, revision, line prices, zone and confirmed total without changing input" do
    now = ~U[2026-12-30 12:00:00Z]

    cart = %CartView{
      branch_id: "branch",
      session_id: "private-session",
      revision: "revision",
      catalog_version: 12
    }

    pricing = %Result{
      lines: [%Line{key: "line", product_id: "item", base_price: 300, quantity: 2, total: 500}],
      subtotal: 600,
      discount: 100,
      total: 500
    }

    quote = %{zone: %{id: "zone"}, price: 150}

    snapshot = PricingSnapshot.from_pricing(cart, pricing, quote, now: now)

    assert snapshot.owner_id == PricingSnapshot.guest_owner("private-session")
    refute snapshot.owner_id =~ "private-session"
    assert snapshot.branch_id == "branch"
    assert snapshot.cart_revision == "revision"
    assert snapshot.catalog_version == 12
    assert snapshot.priced_at == now

    assert snapshot.lines == [
             %{
               key: "line",
               product_id: "item",
               quantity: 2,
               unit_price: 300,
               base_total: 600,
               total: 500,
               gift: false,
               stars_spent: 0,
               modifiers: []
             }
           ]

    assert {snapshot.subtotal, snapshot.discount, snapshot.goods_total, snapshot.delivery_amount,
            snapshot.delivery_zone_id, snapshot.total} == {600, 100, 500, 150, "zone", 650}

    assert {:error, :payment_amount_changed} = PricingSnapshot.confirm(snapshot, 649)
    assert {:ok, :confirmed} = PricingSnapshot.confirm(snapshot, "650")
    assert {:ok, :not_supplied} = PricingSnapshot.confirm(snapshot, nil)
    assert pricing.total == 500
  end
end
