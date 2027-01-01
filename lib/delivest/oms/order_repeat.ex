defmodule Delivest.Oms.OrderRepeat do
  alias Delivest.Oms.{Order, OrderItem, Orders}
  alias Delivest.Oms.Cart.Commands

  def run(cart_id, client_id, order_id) do
    Commands.add_items_owned(
      cart_id,
      :any,
      fn -> order_lines(client_id, order_id) end,
      [],
      client_id
    )
  end

  def run_for_session(cart_id, session_id, client_id, order_id, pricing \\ []) do
    Commands.add_items_owned(
      cart_id,
      {:session, session_id},
      fn -> order_lines(client_id, order_id) end,
      pricing,
      client_id
    )
  end

  def run_for_session_with_report(cart_id, session_id, client_id, order_id, pricing \\ []) do
    Commands.add_items_owned_with_report(
      cart_id,
      {:session, session_id},
      fn -> order_lines(client_id, order_id) end,
      pricing,
      client_id
    )
  end

  defp order_lines(client_id, order_id) do
    case Orders.get_client_order(client_id, order_id) do
      %Order{} = order -> {:ok, lines(order)}
      nil -> {:error, :order_not_found}
    end
  end

  def lines(%Order{items: items}) do
    items
    |> Enum.reject(&(&1.gift or is_nil(&1.product_id)))
    |> Enum.group_by(&{&1.product_id, OrderItem.selection(&1)}, & &1.quantity)
    |> Enum.map(fn {{product_id, selection}, quantities} ->
      {product_id, Enum.sum(quantities), selection}
    end)
  end
end
