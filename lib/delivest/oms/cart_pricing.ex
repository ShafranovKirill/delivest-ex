defmodule Delivest.Oms.CartPricing do
  alias Delivest.Oms.{CartView, PricingSnapshot}
  alias Delivest.Promo

  def apply(%CartView{} = view, overrides \\ []) do
    overrides = Map.new(overrides)

    :telemetry.execute([:delivest, :oms, :cart, :pricing], %{count: 1}, %{
      checkout_platform: overrides[:checkout_platform]
    })

    now = overrides[:now] || DateTime.utc_now(:second)

    result =
      Promo.price(
        CartView.base_items(view),
        context(view, Map.put(overrides, :now, now))
      )

    result = Delivest.Loyalty.Earnings.price(result, view.branch_id)
    snapshot = PricingSnapshot.from_pricing(view, result, %{price: 0}, now: now)
    CartView.with_pricing(view, result, snapshot)
  end

  def context(%CartView{} = view, overrides \\ []) do
    Map.merge(
      %{
        branch_id: view.branch_id,
        client_id: view.client_id,
        authenticated_client_id: view.client_id,
        source: if(view.staff_id, do: "staff", else: "app"),
        fulfillment_type: view.fulfillment_type,
        code: view.promo_code,
        promo_gifts: view.promo_gifts,
        catalog_version: view.catalog_version,
        compiled_promotions: view.compiled_promotions,
        product_snapshot: view.product_snapshot
      },
      Map.new(overrides)
    )
  end
end
