defmodule Delivest.Checkout.Transaction do
  @moduledoc """
  Composes checkout's owner entries in one transaction. Replays short-circuit
  before cart and order writes; certificate verification retries from the start.
  """

  alias Delivest.Oms.{Carts, PricingSnapshot}

  alias Delivest.Oms.Orders.{
    Attrs,
    CartGuard,
    ClientResolver,
    Create,
    DeliveryFee,
    Lines,
    Notifier,
    Pricing,
    StopGuard
  }

  alias Delivest.{Analytics, Loyalty, Payments, Promo, Repo, Storefront}
  alias Ecto.Multi

  def run(attrs, opts \\ []) do
    execute(attrs, opts, nil)
  end

  @doc false
  def multi(attrs, opts, proof) do
    attrs = normalize(attrs, opts)
    compose(attrs, opts, proof)
  end

  defp normalize(attrs, opts) do
    attrs = Attrs.normalize(attrs)
    if opts[:online] == true, do: Map.delete(attrs, "payment_method"), else: attrs
  end

  defp execute(attrs, opts, proof) do
    attrs
    |> multi(opts, proof)
    |> Repo.transaction()
    |> case do
      {:ok, %{idempotency: {:replay, order}}} ->
        {:ok, order, :replay}

      {:ok, %{advanced: order}} ->
        Notifier.publish({:ok, order}, [
          :order,
          if(order.awaiting_payment, do: :updated, else: :created)
        ])
        |> Create.track(opts)

      # The check performs external work only after the transaction rolls back.
      # The retry acquires idempotency and cart locks again.
      {:error, :certificate, {:check, promotion}, _} when is_nil(proof) ->
        case Promo.check_checkout_certificate(promotion) do
          {:ok, verified} -> execute(attrs, opts, verified)
          {:error, reason} -> {:error, :certificate, reason} |> Create.track(opts)
        end

      {:error, step, reason, _} ->
        {:error, step, reason} |> Create.track(opts)
    end
  end

  defp compose(attrs, opts, proof) do
    client_opts = [update_existing: Keyword.get(opts, :update_client, true)]
    pricing = Keyword.get(opts, :pricing, &Pricing.run/3)

    if idempotency = opts[:idempotency] do
      Multi.new()
      |> Multi.run(:idempotency, fn repo, _ ->
        Create.check_idempotency(repo, attrs, idempotency, opts)
      end)
      |> Multi.merge(fn %{idempotency: result} ->
        case result do
          {:replay, _order} -> Multi.new()
          :fresh -> create_multi(attrs, opts, client_opts, pricing, proof)
        end
      end)
    else
      create_multi(attrs, opts, client_opts, pricing, proof)
    end
  end

  defp create_multi(attrs, opts, client_opts, pricing, proof) do
    Multi.new()
    |> validate_cart(attrs, opts, client_opts, proof)
    |> price_cart(attrs, opts, pricing)
    |> persist_order(attrs, opts, proof)
  end

  defp validate_cart(multi, attrs, opts, client_opts, proof) do
    multi
    |> Multi.run(:storefront_maintenance, fn repo, _ ->
      if opts[:public_checkout],
        do: Storefront.ensure_checkout_available(repo, attrs["branch_id"]),
        else: {:ok, :not_public}
    end)
    |> Multi.run(:client_id, fn _, _ -> ClientResolver.resolve(attrs, client_opts) end)
    |> Multi.run(:cart, fn _, _ ->
      CartGuard.acquire(attrs["cart_id"], attrs["branch_id"], nil, opts)
    end)
    |> Multi.run(:certificate, fn _, %{cart: cart} ->
      Promo.prepare_checkout_certificate(cart, proof)
    end)
    |> Multi.run(:fulfillment, fn _, %{cart: cart} -> fulfillment(cart, attrs, opts) end)
    |> Multi.run(:client_order_lock, fn repo, %{cart: cart, client_id: id} ->
      Create.client_order_lock(repo, cart, id, opts)
    end)
  end

  defp price_cart(multi, attrs, opts, pricing) do
    multi
    |> Multi.run(:priced_at, fn _, _ -> {:ok, DateTime.utc_now(:second)} end)
    |> Multi.run(:pricing, fn _, %{cart: cart, client_id: id, priced_at: now} ->
      pricing.(
        cart,
        attrs
        |> Map.put("source", Keyword.get(opts, :source, "app"))
        |> Map.put("_checkout_platform", Create.checkout_platform(opts))
        |> Map.put("_pricing_now", now)
        |> Map.put("_authenticated_client_id", Keyword.get(opts, :authenticated_client_id)),
        id
      )
    end)
    |> Multi.run(:stops, fn _, %{pricing: priced, cart: cart} ->
      StopGuard.check(cart.branch_id, priced, opts)
    end)
    |> Multi.run(:delivery, fn _, %{pricing: priced, cart: cart} ->
      DeliveryFee.run_with_quote(cart.branch_id, attrs, priced, opts)
    end)
    |> Multi.run(:timing, fn _, changes -> Create.check_timing(changes, attrs, opts) end)
    |> Multi.run(:pricing_snapshot, fn _,
                                       %{
                                         cart: cart,
                                         client_id: id,
                                         pricing: priced,
                                         delivery: delivery,
                                         priced_at: now
                                       } ->
      owner =
        if opts[:public_guest],
          do: PricingSnapshot.guest_owner(cart.session_id),
          else: opts[:authenticated_client_id] || id

      {:ok, PricingSnapshot.from_pricing(cart, priced, delivery, owner_id: owner, now: now)}
    end)
    |> Multi.run(:lines, fn _, %{pricing: priced} -> Lines.from_pricing(priced) end)
    |> Multi.run(:payable, fn _, %{pricing_snapshot: snapshot} ->
      if opts[:online] && snapshot.total <= 0,
        do: {:error, :payment_amount_changed},
        else: {:ok, :payable}
    end)
    |> Multi.run(:confirmed_payment_total, fn _, %{pricing_snapshot: snapshot} ->
      PricingSnapshot.confirm(snapshot, opts[:confirmed_payment_total])
    end)
  end

  defp persist_order(multi, attrs, opts, proof) do
    multi
    |> Multi.run(:number, fn repo, %{cart: cart} -> Create.next_number(repo, cart) end)
    |> Multi.run(:analytics_cutoff, fn _, _ -> {:ok, Analytics.checkout_receipts_cutoff()} end)
    |> Create.insert(attrs, opts)
    |> Multi.run(:certificate_export, fn _, %{order: order} ->
      Promo.verify_checkout_certificate(order, proof)
    end)
    |> Multi.run(:analytics_receipts, fn _, %{order: order, analytics_cutoff: as_of_at} ->
      Analytics.capture_checkout_receipts(order, opts, as_of_at)
    end)
    |> Multi.run(:points, fn _, %{order: order} -> Loyalty.spend(order) end)
    |> Multi.run(:payments, fn repo, %{order: order} ->
      Payments.open(repo, order,
        paid_online: opts[:paid_online],
        cash_given: cash_given(attrs),
        payment_context: opts[:payment_context]
      )
    end)
    |> Multi.run(:collected, fn repo, %{order: order} -> collect(repo, order, opts[:collect]) end)
    |> Multi.run(:created, fn repo, %{order: order} ->
      Create.created(repo, order, opts[:actor] || if(opts[:channel], do: :channel))
    end)
    |> Multi.run(:advanced, fn repo, %{order: order} ->
      Create.advance(repo, order, opts[:advance])
    end)
    |> Multi.run(:redemptions, fn _, %{order: order, pricing: priced} ->
      Promo.redeem(order, priced)
    end)
    |> Multi.run(:detached_cart, fn _, %{cart: cart} -> Carts.detach_after_checkout(cart) end)
  end

  defp fulfillment(cart, attrs, opts) do
    if opts[:channel] || opts[:crm] do
      {:ok, :external}
    else
      case Delivest.Fulfillment.check(cart.branch_id, attrs["fulfillment_type"] || "dine_in") do
        :ok -> {:ok, :enabled}
        error -> error
      end
    end
  end

  defp collect(_repo, _order, nil), do: {:ok, nil}
  defp collect(repo, order, by), do: Payments.collect(repo, order, by)

  defp cash_given(%{"cash_given" => value}) when is_integer(value) and value > 0, do: value

  defp cash_given(%{"cash_given" => value}) when is_binary(value) do
    case Integer.parse(value) do
      {amount, ""} when amount > 0 -> amount
      _invalid -> nil
    end
  end

  defp cash_given(_attrs), do: nil
end
