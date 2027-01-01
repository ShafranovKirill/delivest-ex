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
    assert snapshot.source_key == nil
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

  test "source identity separates sessions, clients, channels and relevant time" do
    cart = %CartView{
      branch_id: "branch",
      client_id: "client",
      session_id: "session-a",
      revision: 1,
      catalog_version: 12
    }

    context = %{
      authenticated_client_id: "client",
      source: "app",
      checkout_platform: :web,
      fulfillment_type: "pickup",
      code: "CODE",
      promo_gifts: %{},
      now: ~U[2026-12-30 12:00:00Z]
    }

    key = PricingSnapshot.source_key(cart, context)
    assert byte_size(key) == 64
    refute key =~ "session-a"

    for changed <- [
          {%{cart | session_id: "session-b"}, context},
          {%{cart | client_id: "other"}, context},
          {%{cart | branch_id: "other"}, context},
          {%{cart | catalog_version: 13}, context},
          {cart, %{context | checkout_platform: :android}},
          {cart, Map.put(context, :client_id, "effective-client")},
          {cart, Map.put(context, :branch_id, "effective-branch")},
          {cart, Map.put(context, :catalog_version, 13)},
          {cart, Map.put(context, :except_order_id, "edited-order")},
          {cart, %{context | fulfillment_type: "delivery"}},
          {cart, %{context | code: "OTHER"}},
          {cart, %{context | promo_gifts: %{gift: ["item"]}}},
          {cart, %{context | now: ~U[2026-12-30 12:00:01Z]}}
        ] do
      {other_cart, other_context} = changed
      refute PricingSnapshot.source_key(other_cart, other_context) == key
    end
  end
end
