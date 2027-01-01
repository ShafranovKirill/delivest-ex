defmodule Delivest.Oms.CartPromo do
  alias Delivest.Oms.{CartPricing, Carts, CartView, Pricing, PricingSnapshot}
  alias Delivest.Oms.CartOwnership
  alias Delivest.Repo
  alias Delivest.Oms.Cart
  alias Delivest.Promo.PromoCode

  def apply_code(cart_id, code), do: apply_code(cart_id, code, :any)

  def apply_code(cart_id, code, session_id, pricing \\ []) do
    pricing = freeze_time(pricing)

    view =
      if session_id == :any,
        do: Carts.snapshot_by_id(cart_id),
        else: Carts.snapshot_for_session(cart_id, session_id)

    with %CartView{} = view <- view || {:error, :cart_not_found},
         {:ok, code} <- normalize(code),
         priced = CartPricing.apply(view, Keyword.put(pricing, :code, code)),
         :ok <- accept(priced.code),
         :ok <- Delivest.Promo.CertificateReward.verify_cart(priced) do
      change_code(cart_id, code, session_id, pricing, {view, priced})
    end
  end

  def remove_code(cart_id), do: remove_code(cart_id, :any)

  def remove_code(cart_id, session_id, pricing \\ []),
    do: change_code(cart_id, nil, session_id, pricing, nil)

  def set_fulfillment(cart_id, fulfillment_type),
    do: Carts.update_context(cart_id, %{fulfillment_type: fulfillment_type})

  def set_fulfillment(cart_id, fulfillment_type, session_id, pricing \\ []),
    do:
      Carts.update_context_for_session(
        cart_id,
        %{fulfillment_type: fulfillment_type},
        session_id,
        pricing
      )

  def bind_client(%CartView{client_id: client_id} = view, client_id), do: {:ok, view}

  def bind_client(%CartView{id: cart_id}, client_id),
    do: Carts.update_context(cart_id, %{client_id: client_id})

  def choose_gifts(cart_id, promotion_id, ids), do: choose_gifts(cart_id, promotion_id, ids, :any)

  def choose_gifts(cart_id, promotion_id, ids, session_id, pricing \\ []) do
    pricing = freeze_time(pricing)

    mutate(cart_id, session_id, pricing, fn cart ->
      snapshot = Carts.unpriced_snapshot(cart)
      view = CartPricing.apply(snapshot, pricing)
      promotion = Enum.find(view.promotions, &(&1.promotion_id == promotion_id))
      choice = promotion && promotion.gift_choice

      cond do
        is_nil(choice) ->
          Repo.rollback({:promo, :gift_not_available})

        not is_list(ids) ->
          Repo.rollback({:promo, :gift_invalid})

        ids != [] and not choice.available ->
          Repo.rollback({:promo, :gift_not_available})

        length(Enum.uniq(ids)) != length(ids) or
          (ids != [] and length(ids) != choice.required) or
            Enum.any?(ids, fn id -> not Enum.any?(choice.options, &(&1.product_id == id)) end) ->
          Repo.rollback({:promo, :gift_invalid})

        true ->
          choices = cart.promo_gifts || %{}

          choices =
            if ids == [],
              do: Map.delete(choices, promotion_id),
              else: Map.put(choices, promotion_id, ids)

          {%{promo_gifts: choices}, {snapshot, view}}
      end
    end)
  end

  defp change_code(cart_id, code, session_id, pricing, checked) do
    mutate(cart_id, session_id, pricing, fn cart ->
      choices = cart.promo_gifts || %{}
      old = if cart.promo_code, do: Delivest.Promo.Codes.find(cart.branch_id, cart.promo_code)

      choices =
        if old && cart.promo_code != code,
          do: Map.delete(choices, old.promotion_id),
          else: choices

      {%{promo_code: code, promo_gifts: choices}, checked}
    end)
  end

  defp mutate(cart_id, session_id, pricing, fun) do
    pricing = freeze_time(pricing)
    scope = if session_id == :any, do: :any, else: {:session, session_id}

    with {:ok, {snapshot, checked}} <-
           CartOwnership.mutate(cart_id, scope, fn cart ->
             {attrs, checked} = fun.(cart)
             updated = cart |> Cart.context_changeset(attrs) |> Repo.update!()
             {:ok, {Carts.unpriced_snapshot(updated), checked}}
           end) do
      Cachex.del(:cart_cache, snapshot.id)

      priced =
        case checked do
          {^snapshot, %CartView{} = candidate} ->
            source_key = PricingSnapshot.source_key(snapshot, Pricing.context(snapshot, pricing))
            if candidate.pricing_source_key == source_key, do: candidate

          _ ->
            nil
        end

      {:ok, priced || CartPricing.apply(snapshot, pricing)}
    end
  end

  defp normalize(code) when is_binary(code) do
    case PromoCode.normalize(code) do
      "" -> {:error, {:promo, :not_found}}
      code -> {:ok, code}
    end
  end

  defp normalize(_code), do: {:error, {:promo, :not_found}}

  defp accept(%{status: :rejected, reason: reason}), do: {:error, {:promo, reason}}
  defp accept(_state), do: :ok

  defp freeze_time(pricing),
    do: Keyword.put_new(pricing, :now, DateTime.utc_now(:second))
end
