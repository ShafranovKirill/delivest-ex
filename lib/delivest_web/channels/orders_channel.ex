defmodule DelivestWeb.OrdersChannel do
  use DelivestWeb, :channel

  alias Delivest.Mobile.Sessions
  alias Delivest.Oms.{OrderFlow, Orders}
  alias DelivestWeb.Client.Order.OrderJSON

  @impl true
  def join("orders", _params, socket) do
    if authorized?(socket) do
      Orders.subscribe_owner(:session, socket.assigns.session_id)
      Orders.subscribe_owner(:client, socket.assigns.client_id)
      {:ok, assign(socket, last_pushed: nil)}
    else
      {:error, %{code: "unauthorized"}}
    end
  end

  @impl true
  def handle_info({:client_order, order}, socket) do
    if authorized?(socket), do: push_order(order, socket), else: {:stop, :normal, socket}
  end

  defp authorized?(%{assigns: %{mobile_orders: claims}}),
    do: Sessions.order_socket_active?(claims)

  defp authorized?(_socket), do: true

  defp push_order(order, socket) do
    if Orders.owned_by?(order, socket.assigns.session_id, socket.assigns.client_id) do
      payload = %{
        v: 1,
        order: OrderJSON.active_order_data(order),
        active: OrderFlow.active?(order)
      }

      if payload == socket.assigns.last_pushed do
        {:noreply, socket}
      else
        push(socket, "order", payload)
        {:noreply, assign(socket, last_pushed: payload)}
      end
    else
      {:noreply, socket}
    end
  end
end
