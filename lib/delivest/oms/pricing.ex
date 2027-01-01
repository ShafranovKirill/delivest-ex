defmodule Delivest.Oms.Pricing do
  @moduledoc "Shared cart pricing inputs and promotion stage for preview, edit and final checks."

  alias Delivest.Oms.CartView
  alias Delivest.Promo

  @modes [:preview, :edit, :commit]

  def base(%CartView{} = cart, context, mode) when mode in @modes do
    Promo.price(CartView.base_items(cart), context)
  end

  def context(%CartView{} = cart, overrides \\ []) do
    Map.merge(
      %{
        branch_id: cart.branch_id,
        client_id: cart.client_id,
        authenticated_client_id: cart.client_id,
        source: if(cart.staff_id, do: "staff", else: "app"),
        fulfillment_type: cart.fulfillment_type,
        code: cart.promo_code,
        promo_gifts: cart.promo_gifts,
        catalog_version: cart.catalog_version,
        compiled_promotions: cart.compiled_promotions,
        product_snapshot: cart.product_snapshot
      },
      Map.new(overrides)
    )
  end
end
