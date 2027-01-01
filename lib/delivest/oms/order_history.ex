defmodule Delivest.OrderHistory do
  @moduledoc "Public owner-scoped order history and follow-up commands for client adapters."

  alias Delivest.Oms.Orders

  defdelegate active(session_id, client_id), to: Orders, as: :list_active_orders

  defdelegate active_page(session_id, client_id, limit, cursor),
    to: Orders,
    as: :list_active_orders_page

  defdelegate client_orders(client_id, branch_scope), to: Orders, as: :list_client_orders

  defdelegate client_orders_page(client_id, limit, cursor),
    to: Orders,
    as: :list_client_orders_page

  defdelegate get_for_owner(session_id, client_id, order_id), to: Orders, as: :get_order_for_owner
  defdelegate cancel(session_id, client_id, order_id), to: Orders, as: :cancel_by_client
  defdelegate payment_link(session_id, client_id, order_id, fallback?), to: Orders
end
