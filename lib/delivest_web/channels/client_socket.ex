defmodule DelivestWeb.ClientSocket do
  use Phoenix.Socket

  alias Delivest.Mobile.Sessions
  alias DelivestWeb.ClientToken

  channel "orders", DelivestWeb.OrdersChannel
  channel "storefront:*", DelivestWeb.StorefrontChannel
  channel "auth:*", DelivestWeb.AuthChannel

  @impl true
  def connect(%{"token" => token}, socket, _connect_info) when is_binary(token) do
    case ClientToken.verify_socket(token) do
      {:ok, %{session_id: session_id, client_id: client_id}} ->
        {:ok, assign(socket, session_id: session_id, client_id: client_id)}

      {:error, _reason} ->
        connect_mobile_orders(token, socket)
    end
  end

  def connect(_params, _socket, _connect_info), do: :error

  defp connect_mobile_orders(token, socket) do
    with {:ok, claims} <- ClientToken.verify_mobile_order_socket(token),
         true <- Sessions.order_socket_active?(claims) do
      {:ok, assign(socket, session_id: nil, client_id: claims.client_id, mobile_orders: claims)}
    else
      _ -> :error
    end
  end

  @impl true
  def id(_socket), do: nil
end
