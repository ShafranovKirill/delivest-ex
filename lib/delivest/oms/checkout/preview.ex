defmodule Delivest.Checkout.Preview do
  @moduledoc "Read-only checkout estimate for the owner of a cart. Checkout recalculates it under lock."

  alias Delivest.Fulfillment
  alias Delivest.Loyalty.{Redeem, Rewards}
  alias Delivest.Oms.Cart.Read
  alias Delivest.Oms.{CartView, PricingSnapshot}
  alias Delivest.Oms.Orders.{DeliveryFee, Pricing, StopGuard}

  def for_session(cart_id, session_id, client_id, attrs, opts \\ []) do
    case Read.snapshot_for_session(cart_id, session_id, force: true) do
      %CartView{client_id: ^client_id} = cart -> preview(cart, attrs, client_id, opts)
      _ -> {:error, :cart_not_found}
    end
  end

  defp preview(cart, attrs, client_id, opts) do
    fulfillment = attrs["fulfillment_type"] || cart.fulfillment_type || "dine_in"
    now = DateTime.utc_now(:second)

    spend = if(attrs["spend_points"] == true, do: :max, else: 0)

    with :ok <- branch_matches(cart, attrs),
         true <- fulfillment in ~w(delivery pickup dine_in) or {:error, :fulfillment_unavailable},
         :ok <- Fulfillment.check(cart.branch_id, fulfillment),
         {:ok, priced} <- price(cart, client_id, fulfillment, now, spend, opts),
         {:ok, :available} <- StopGuard.check(cart.branch_id, priced, source: "app") do
      attrs = Map.put(attrs, "fulfillment_type", fulfillment)
      reward_cost = Rewards.cost(cart, priced.products)
      applied = priced.points - reward_cost

      allowed =
        if spend == :max,
          do: applied,
          else: Redeem.available(priced, cart, client_id)

      data = %{
        branch_id: cart.branch_id,
        cart_revision: cart.revision,
        catalog_version: cart.catalog_version,
        goods_total: priced.total,
        allowed_points: allowed,
        applied_points: applied,
        earned_base_stars: priced.base_stars,
        points_earned: priced.points_earned
      }

      case DeliveryFee.run_with_quote(cart.branch_id, attrs, priced, source: "app") do
        {:ok, delivery} ->
          snapshot = PricingSnapshot.from_pricing(cart, priced, delivery, now: now)

          quote = %{
            status: :ok,
            price: snapshot.delivery_amount,
            minutes: delivery.minutes,
            zone_id: snapshot.delivery_zone_id
          }

          {:ok, Map.merge(data, %{status: :ok, delivery: quote, total: snapshot.total})}

        {:error, reason} ->
          delivery = delivery_error(reason)
          {:ok, Map.merge(data, %{status: delivery.status, delivery: delivery, total: nil})}
      end
    end
  end

  defp price(cart, client_id, fulfillment, now, points, opts) do
    Pricing.run(
      cart,
      %{
        "fulfillment_type" => fulfillment,
        "source" => "app",
        "spend_points" => points,
        "_pricing_now" => now,
        "_authenticated_client_id" => client_id,
        "_checkout_platform" => Keyword.get(opts, :checkout_platform, :web)
      },
      client_id
    )
  end

  defp branch_matches(%CartView{branch_id: nil}, _attrs), do: {:error, :cart_not_found}
  defp branch_matches(_cart, %{"branch_id" => nil}), do: :ok
  defp branch_matches(_cart, attrs) when not is_map_key(attrs, "branch_id"), do: :ok
  defp branch_matches(%CartView{branch_id: id}, %{"branch_id" => id}), do: :ok
  defp branch_matches(_cart, _attrs), do: {:error, :cart_not_found}

  defp delivery_error({:below_minimum, amount}),
    do: %{status: :below_minimum, price: nil, minutes: nil, zone_id: nil, min_order: amount}

  defp delivery_error(reason),
    do: %{status: reason, price: nil, minutes: nil, zone_id: nil}
end
