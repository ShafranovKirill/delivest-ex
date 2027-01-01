defmodule Delivest.Oms do
  alias Delivest.Checkout.Creation
  alias Delivest.Oms.{CartPromo, OrderFlow, OrderRepeat, Orders, Carts}
  alias Delivest.Oms.Orders.ScheduleGuard

  defdelegate kitchen_account?(staff), to: Delivest.Oms.Kitchen, as: :account?
  defdelegate kitchen_working?(branch, enabled?), to: Delivest.Oms.Kitchen, as: :working?

  defdelegate create_order(attrs, opts \\ []), to: Creation
  defdelegate order_short_number(order), to: Delivest.Oms.Order, as: :short_number
  defdelegate update_order(order, attrs, opts \\ []), to: Orders
  defdelegate update_payment_method(order, attrs, actor \\ :system), to: Orders
  defdelegate advance_order(order, to, by, opts \\ []), to: Orders
  defdelegate cancel_order(order, by, attrs), to: Orders
  defdelegate cancel_by_client(session_id, client_id, order_id), to: Orders
  defdelegate payment_link(session_id, client_id, order_id), to: Orders
  defdelegate payment_link(session_id, client_id, order_id, fallback?), to: Orders
  defdelegate soft_delete_order(order, actor \\ :system), to: Orders
  defdelegate create_draft_cart(order), to: Orders
  defdelegate list_active_orders(session_id, client_id \\ nil), to: Orders
  defdelegate list_client_orders(client_id, branch_scope, limit \\ 50), to: Orders
  defdelegate count_client_orders(client_id), to: Orders
  defdelegate sold_orders(query), to: Orders
  defdelegate sold_filter(), to: Orders
  defdelegate cancelled_filter(), to: Orders
  defdelegate lost_filter(), to: Orders
  defdelegate get_order(id), to: Orders
  defdelegate update_order_crm(order, attrs), to: Orders
  defdelegate mark_crm_route_changed(branch_id, order_ids, sync_worker, alert), to: Orders
  defdelegate update_order_channel(order, attrs), to: Orders
  defdelegate ahead?(from, to), to: OrderFlow
  defdelegate next_opening(info, now, cook_by), to: ScheduleGuard
  defdelegate physical_open?(info, now), to: ScheduleGuard
  defdelegate ordering_open?(info, now), to: ScheduleGuard
  defdelegate intake_decision(branch, franchise, opts), to: Delivest.OrderIntake, as: :decide

  defdelegate intake_maintenance(franchise_enabled, branch_enabled),
    to: Delivest.OrderIntake,
    as: :maintenance

  defdelegate payment_confirmed(order, change), to: Orders
  defdelegate open_after_payment(repo, order), to: Orders
  defdelegate record_payment_event(repo, order, payment, change, by), to: Orders
  defdelegate active_order?(order), to: OrderFlow, as: :active?
  defdelegate staff_actor(by), to: OrderFlow, as: :staff

  defdelegate get_or_create_cart(opts), to: Carts
  defdelegate get_cart(opts), to: Carts
  defdelegate get_cart_by_id(cart_id, opts \\ []), to: Carts
  defdelegate create_cart(attrs), to: Carts
  defdelegate clear_cart(cart_id), to: Carts
  defdelegate add_item(cart_id, product_id, quantity \\ 1), to: Carts
  defdelegate repeat_order(cart_id, client_id, order_id), to: OrderRepeat, as: :run

  defdelegate repeat_order_for_session(cart_id, session_id, client_id, order_id, pricing \\ []),
    to: Carts

  defdelegate remove_item(cart_id, product_id, opts \\ []), to: Carts
  defdelegate remove_item_for_session(cart_id, key, opts, session_id, pricing \\ []), to: Carts
  defdelegate replace_item(cart_id, key, modifiers), to: Carts
  defdelegate delete_cart(cart_or_id), to: Carts
  defdelegate detach_cart(cart_or_id), to: Carts
  defdelegate update_cart_context(cart_id, attrs), to: Carts, as: :update_context

  defdelegate update_cart_context_for_session(cart_id, attrs, session_id, pricing \\ []),
    to: Carts,
    as: :update_context_for_session

  defdelegate choose_promotion_gifts(cart_id, promotion_id, ids), to: CartPromo, as: :choose_gifts

  defdelegate choose_promotion_gifts(cart_id, promotion_id, ids, session_id, pricing \\ []),
    to: CartPromo,
    as: :choose_gifts

  defdelegate apply_promo_code(cart_id, code), to: CartPromo, as: :apply_code

  defdelegate apply_promo_code(cart_id, code, session_id, pricing \\ []),
    to: CartPromo,
    as: :apply_code

  defdelegate remove_promo_code(cart_id), to: CartPromo, as: :remove_code

  defdelegate remove_promo_code(cart_id, session_id, pricing \\ []),
    to: CartPromo,
    as: :remove_code

  defdelegate set_cart_fulfillment(cart_id, fulfillment_type), to: CartPromo, as: :set_fulfillment

  defdelegate set_cart_fulfillment(cart_id, fulfillment_type, session_id, pricing \\ []),
    to: CartPromo,
    as: :set_fulfillment

  defdelegate bind_cart_client(cart_view, client_id), to: CartPromo, as: :bind_client
end
