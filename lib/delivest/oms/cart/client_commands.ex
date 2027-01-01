defmodule Delivest.Cart.Commands do
  @moduledoc "Public owner-scoped cart commands for client adapters."

  alias Delivest.Oms.Cart.Commands, as: Inner
  alias Delivest.Oms.{CartPromo, OrderRepeat}

  def session_cart(opts, client_id, mode, pricing) when is_list(opts) and is_list(pricing) do
    case Keyword.get(opts, :session_id) do
      session_id when is_binary(session_id) and byte_size(session_id) > 0 ->
        scoped_opts = Keyword.take(opts, [:session_id, :branch_id, :force])

        scoped_pricing =
          case Keyword.get(pricing, :checkout_platform) do
            platform when platform in [:web, :android] -> [checkout_platform: platform]
            _ -> []
          end

        Inner.session_cart(scoped_opts, client_id, mode, scoped_pricing)

      _ ->
        {:error, :cart_not_found}
    end
  end

  def session_cart(_opts, _client_id, _mode, _pricing), do: {:error, :cart_not_found}
  defdelegate clear_cart_for_session(cart_id, session_id, pricing), to: Inner

  defdelegate add_item_for_session(cart_id, product_id, quantity, modifiers, session_id, pricing),
    to: Inner

  def add_star_item_for_session(cart_id, product_id, quantity, session_id, client_id, pricing)
      when is_binary(client_id) and is_binary(session_id) do
    Inner.add_star_item_for_session(cart_id, product_id, quantity, session_id, client_id, pricing)
  end

  def add_star_item_for_session(cart_id, _, _, session_id, _, _) do
    if Inner.owned_by_session?(cart_id, session_id),
      do: {:error, :product_unavailable},
      else: {:error, :cart_not_found}
  end

  defdelegate replace_item_for_session(cart_id, key, modifiers, session_id, pricing), to: Inner
  defdelegate remove_item_for_session(cart_id, key, opts, session_id, pricing), to: Inner

  def apply_code(cart_id, code, session_id, pricing) when is_binary(session_id),
    do: CartPromo.apply_code(cart_id, code, session_id, pricing)

  def apply_code(_cart_id, _code, _session_id, _pricing), do: {:error, :cart_not_found}

  def remove_code(cart_id, session_id, pricing) when is_binary(session_id),
    do: CartPromo.remove_code(cart_id, session_id, pricing)

  def remove_code(_cart_id, _session_id, _pricing), do: {:error, :cart_not_found}

  def set_fulfillment(cart_id, type, session_id, pricing) when is_binary(session_id),
    do: CartPromo.set_fulfillment(cart_id, type, session_id, pricing)

  def set_fulfillment(_cart_id, _type, _session_id, _pricing), do: {:error, :cart_not_found}

  def choose_gifts(cart_id, promotion_id, ids, session_id, pricing)
      when is_binary(session_id),
      do: CartPromo.choose_gifts(cart_id, promotion_id, ids, session_id, pricing)

  def choose_gifts(_cart_id, _promotion_id, _ids, _session_id, _pricing),
    do: {:error, :cart_not_found}

  defdelegate repeat_for_session_with_report(cart_id, session_id, client_id, order_id, pricing),
    to: OrderRepeat,
    as: :run_for_session_with_report
end
