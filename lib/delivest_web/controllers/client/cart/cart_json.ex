defmodule DelivestWeb.Client.Cart.CartJSON do
  alias Delivest.Net.Stops
  alias Delivest.Net.Products
  alias Delivest.Integrations.Crm
  alias Delivest.Identity
  alias Delivest.Oms.CartView
  alias Delivest.Oms.OrderTiming
  alias DelivestWeb.Client.Cart.PromoJSON

  def show(%{cart: %CartView{} = cart, repeat: report}) do
    %{data: Map.put(cart_data(cart), :repeat, report)}
  end

  def show(%{cart: %CartView{} = cart}) do
    %{data: cart_data(cart)}
  end

  def show(%{cart: nil}) do
    %{data: nil}
  end

  defp cart_data(%CartView{} = cart) do
    stopped = stopped_ids(cart.branch_id)
    combo_ids = unavailable_combo_ids(cart)

    %{
      id: cart.id,
      revision: cart.revision,
      session_id: cart.session_id,
      branch_id: cart.branch_id,
      fulfillment_type: cart.fulfillment_type,
      items: Enum.map(cart.items, &item_data(&1, stopped, combo_ids)),
      total_quantity: cart.total_quantity,
      subtotal_amount: cart.subtotal_amount,
      discount_amount: cart.discount_amount,
      total_amount: cart.total_amount,
      prep_minutes: prep_minutes(cart),
      points_earned: cart.points_earned,
      base_stars: cart.base_stars,
      product_stars: cart.product_stars,
      promo_code: PromoJSON.code(cart.code),
      promotions: Enum.map(cart.promotions, &PromoJSON.applied/1),
      hints: Enum.map(cart.hints, &PromoJSON.hint/1)
    }
  end

  defp prep_minutes(%CartView{branch_id: nil}), do: nil

  defp prep_minutes(%CartView{} = cart) do
    if OrderTiming.get(cart.branch_id).mode == :calculated,
      do: OrderTiming.cart_prep_minutes(cart.branch_id, cart.items),
      else: nil
  end

  defp stopped_ids(nil), do: MapSet.new()
  defp stopped_ids(branch_id), do: Stops.stopped_ids(branch_id)

  defp unavailable_combo_ids(%CartView{branch_id: nil}), do: MapSet.new()
  defp unavailable_combo_ids(%CartView{items: []}), do: MapSet.new()

  defp unavailable_combo_ids(%CartView{} = cart) do
    with {:ok, branch} <- Identity.get_branch(cart.branch_id, preload: [:info]),
         provider when not is_nil(provider) <- Crm.provider_for(branch, "app") do
      ids = Enum.map(cart.items, & &1.product_id)
      products = Products.list_branch_cart_products_by_ids(cart.branch_id, ids)

      MapSet.new(ids, fn id ->
        case products[id] do
          %{is_combo: true} -> id
          _ -> nil
        end
      end)
      |> MapSet.delete(nil)
    else
      _ -> MapSet.new()
    end
  end

  defp item_data(item, stopped, combo_ids) do
    combo_unavailable = MapSet.member?(combo_ids, item.product_id)

    %{
      key: Map.get(item, :key, item.product_id),
      product_id: item.product_id,
      name: item.name,
      image_url: item.image_url,
      price: item.price,
      quantity: item.quantity,
      total_price: item.total_price,
      base_total: Map.get(item, :base_total, item.total_price),
      gift: Map.get(item, :gift, false),
      stars_reward: Map.get(item, :stars_reward, 0),
      stars: Map.get(item, :stars, false),
      stars_price: Map.get(item, :stars_price),
      promotion_ids: Map.get(item, :promotion_ids, []),
      stopped: MapSet.member?(stopped, item.product_id),
      unavailable: Map.get(item, :unavailable, false) or combo_unavailable,
      unavailable_reason:
        if(combo_unavailable,
          do: :combo_requires_delivest,
          else: Map.get(item, :unavailable_reason)
        ),
      modifiers: Enum.map(Map.get(item, :modifiers, []), &modifier/1)
    }
  end

  def modifier(choice) do
    %{
      id: Map.get(choice, :id, Map.get(choice, :modifier_id)),
      group_name: choice.group_name,
      name: choice.name,
      price: choice.price,
      quantity: choice.quantity
    }
  end
end
