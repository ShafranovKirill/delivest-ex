defmodule Delivest.Oms.CartPricing do
  alias Delivest.Oms.{CartView, Pricing, PricingSnapshot}

  def apply(%CartView{} = view, overrides \\ []) do
    overrides = Map.new(overrides)

    :telemetry.execute([:delivest, :oms, :cart, :pricing], %{count: 1}, %{
      checkout_platform: overrides[:checkout_platform]
    })

    now = overrides[:now] || DateTime.utc_now(:second)
    context = Pricing.context(view, Map.put(overrides, :now, now))
    result = Pricing.base(view, context, :preview)
    source_key = PricingSnapshot.source_key(view, context)

    result = Delivest.Loyalty.Earnings.price(result, view.branch_id)

    snapshot =
      PricingSnapshot.from_pricing(view, result, %{price: 0}, now: now, source_key: source_key)

    CartView.with_pricing(view, result, snapshot)
  end

  def context(%CartView{} = view, overrides \\ []), do: Pricing.context(view, overrides)
end
