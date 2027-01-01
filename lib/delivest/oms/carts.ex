defmodule Delivest.Oms.Carts do
  @moduledoc "Stable cart API; commands and unpriced catalog projection live separately."
  alias Delivest.Oms.Cart.Commands
  alias Delivest.Oms.Cart.Read
  alias Delivest.Oms.OrderRepeat

  defdelegate star_key(), to: Commands
  defdelegate item_key(product_id, modifier_key), to: Commands
  defdelegate parse_item_key(key), to: Commands
  defdelegate get_or_create_cart(opts), to: Commands
  defdelegate session_cart(opts, client_id, mode, pricing), to: Commands
  defdelegate get_cart(opts), to: Read
  defdelegate get_cart_by_id(cart_id, opts \\ []), to: Read
  defdelegate get_cart_by_id_for_session(cart_id, session_id, opts \\ []), to: Read
  defdelegate snapshot_by_id(cart_id), to: Read
  defdelegate snapshot_for_session(cart_id, session_id, opts \\ []), to: Read
  defdelegate create_cart(attrs), to: Commands
  defdelegate clear_cart(cart_id), to: Commands
  defdelegate clear_cart_for_session(cart_id, session_id, pricing \\ []), to: Commands
  defdelegate owned_by_session?(cart_id, session_id), to: Commands
  defdelegate add_item(cart_id, product_id, quantity \\ 1, modifiers \\ nil), to: Commands

  defdelegate add_item_for_session(
                cart_id,
                product_id,
                quantity,
                modifiers,
                session_id,
                pricing \\ []
              ),
              to: Commands

  defdelegate add_star_item(cart_id, product_id, quantity \\ 1), to: Commands

  defdelegate add_star_item_for_session(cart_id, product_id, quantity, session_id, pricing \\ []),
    to: Commands

  defdelegate replace_item(cart_id, key, modifiers), to: Commands

  defdelegate replace_item_for_session(cart_id, key, modifiers, session_id, pricing \\ []),
    to: Commands

  defdelegate add_items(cart_id, lines), to: Commands

  defdelegate repeat_order_for_session(cart_id, session_id, client_id, order_id, pricing \\ []),
    to: OrderRepeat,
    as: :run_for_session

  defdelegate add_items_for_session(cart_id, session_id, load_lines, pricing \\ []), to: Commands
  defdelegate remove_item(cart_id, key, opts \\ []), to: Commands
  defdelegate remove_item_for_session(cart_id, key, opts, session_id, pricing \\ []), to: Commands
  defdelegate delete_cart(cart), to: Commands
  defdelegate build_cart_view(cart), to: Read
  defdelegate build_cart_view(cart, products), to: Read
  defdelegate update_context(cart_id, attrs), to: Commands
  defdelegate update_context_for_session(cart_id, attrs, session_id, pricing \\ []), to: Commands
  defdelegate detach_cart(cart), to: Commands
  defdelegate detach_after_checkout(cart), to: Commands
  defdelegate unpriced_snapshot(cart), to: Read
end
