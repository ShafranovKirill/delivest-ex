defmodule Delivest.Oms.Orders.Pricing do
  alias Delivest.Oms.{CartView, Order}
  alias Delivest.Oms.Pricing, as: SharedPricing
  alias Delivest.Loyalty.Redeem
  alias Delivest.Net

  @default_fulfillment "dine_in"

  def run(%CartView{} = cart, attrs, client_id, order \\ nil) do
    result =
      SharedPricing.base(
        cart,
        SharedPricing.context(cart,
          client_id: client_id,
          authenticated_client_id:
            if(order,
              do: unless(order.guest_session_access, do: order.client_id),
              else: attrs["_authenticated_client_id"]
            ),
          source: (order && order.source) || attrs["source"] || "app",
          checkout_platform:
            if(order, do: order.checkout_platform, else: attrs["_checkout_platform"]),
          fulfillment_type: fulfillment(attrs, order),
          except_order_id: order && order.id,
          compiled_promotions: cart.compiled_promotions,
          product_snapshot: cart.product_snapshot,
          now: attrs["_pricing_now"]
        ),
        if(order, do: :edit, else: :commit)
      )

    product_ids =
      (Enum.map(result.lines, & &1.product_id) ++
         Enum.map(CartView.star_items(cart), & &1.product_id))
      |> Enum.uniq()

    products =
      cart.product_snapshot ||
        Net.list_branch_products_by_ids(cart.branch_id, product_ids, preload: [:category])

    result = %{result | products: products, total_before_stars: result.total}

    with :ok <- validate_products(products, product_ids),
         :ok <- validate_gifts(result, cart.promo_gifts),
         {:ok, _} <- ensure_expected(result, attrs["expected_total"]),
         {:ok, result} <-
           result |> redeem(attrs, client_id, cart, order),
         {:ok, result} <-
           Delivest.Loyalty.Rewards.price(
             result,
             cart,
             client_id,
             if(order, do: order.points_spent, else: 0),
             products
           ) do
      {:ok, Delivest.Loyalty.Earnings.price(result, cart.branch_id, products)}
    end
  end

  defp validate_products(products, ids) do
    if Enum.all?(ids, &Map.has_key?(products, &1)), do: :ok, else: {:error, :product_unavailable}
  end

  defp validate_gifts(result, choices) do
    invalid =
      Enum.any?(result.applied, fn applied ->
        choice = applied.gift_choice
        saved = Map.get(choices, applied.promotion_id, [])

        choice && saved != [] &&
          (not choice.available or length(choice.selected) != choice.required)
      end)

    if invalid, do: {:error, :promo_gift_not_available}, else: :ok
  end

  defp redeem(result, _attrs, _client_id, _cart, %Order{points_spent: stars} = order)
       when is_integer(stars) and stars > 0,
       do: Redeem.reapply(result, max(stars - reward_cost(order), 0))

  # Only the read-only preview passes the atom. Checkout accepts a concrete amount.
  defp redeem(result, %{"spend_points" => :max}, client_id, cart, nil),
    do: Redeem.reapply(result, Redeem.available(result, cart, client_id))

  defp redeem(result, attrs, client_id, cart, _order),
    do: Redeem.plan(result, attrs, client_id, cart.branch_id)

  defp reward_cost(order) do
    order = Delivest.Repo.preload(order, :items)
    Enum.sum(Enum.map(order.items, &(&1.stars_spent * &1.quantity)))
  end

  defp fulfillment(%{"fulfillment_type" => type}, _order) when type not in [nil, ""],
    do: to_string(type)

  defp fulfillment(_attrs, %Order{fulfillment_type: type}), do: to_string(type)
  defp fulfillment(_attrs, _order), do: @default_fulfillment

  defp ensure_expected(result, nil), do: {:ok, result}

  defp ensure_expected(result, expected) do
    case parse(expected) do
      {:ok, expected} when result.total > expected -> {:error, :price_changed}
      _ -> {:ok, result}
    end
  end

  defp parse(value) when is_integer(value), do: {:ok, value}

  defp parse(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> {:ok, int}
      _ -> :error
    end
  end

  defp parse(_value), do: :error
end
