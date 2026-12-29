defmodule Delivest.Oms.Orders.Create do
  import Ecto.Query

  alias Delivest.Audit
  alias Delivest.Analytics.OrderReceipts
  alias Delivest.Oms.{Carts, Order, OrderEvents, PricingSnapshot}
  alias Delivest.Oms.Order.OrderNumber
  alias Delivest.Oms.OrderTiming

  alias Delivest.Oms.Orders.{
    Assembler,
    Attrs,
    CartGuard,
    ClientResolver,
    DeliveryFee,
    Lines,
    Notifier,
    Pricing,
    ScheduleGuard,
    StatusChange,
    StopGuard
  }

  alias Delivest.{Loyalty, Payments, Promo, Repo}
  alias Delivest.Promo.CertificateReward
  alias Ecto.Multi

  def run(attrs, opts \\ []) do
    online? = Keyword.get(opts, :online, false)
    attrs = attrs |> Attrs.normalize() |> online_attrs(online?)
    client_opts = [update_existing: Keyword.get(opts, :update_client, true)]
    pricing = Keyword.get(opts, :pricing, &Pricing.run/3)

    transact(attrs, opts, client_opts, pricing, nil)
  end

  defp transact(attrs, opts, client_opts, pricing, proof) do
    multi =
      if idempotency = opts[:idempotency] do
        Multi.new()
        |> Multi.run(:idempotency, fn repo, _ ->
          check_idempotency(repo, attrs, idempotency, opts)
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

    multi
    |> Repo.transaction()
    |> case do
      {:ok, %{idempotency: {:replay, order}}} ->
        {:ok, order, :replay}

      {:ok, %{advanced: order}} ->
        Notifier.publish({:ok, order}, [
          :order,
          if(order.awaiting_payment, do: :updated, else: :created)
        ])
        |> track(opts)

      # Roll back before waiting for Frontpad. Replay and cart ownership are
      # checked again when we take the locks for the final write.
      {:error, :certificate, {:check, promotion}, _} when is_nil(proof) ->
        case CertificateReward.check_promotion(promotion) do
          {:ok, verified} -> transact(attrs, opts, client_opts, pricing, verified)
          {:error, reason} -> {:error, :certificate, reason} |> track(opts)
        end

      {:error, step, reason, _} ->
        {:error, step, reason} |> track(opts)
    end
  end

  defp create_multi(attrs, opts, client_opts, pricing, proof) do
    Multi.new()
    |> Multi.run(:storefront_maintenance, fn repo, _ ->
      if opts[:public_checkout],
        do: Delivest.Storefront.Maintenance.ensure_available(repo, attrs["branch_id"]),
        else: {:ok, :not_public}
    end)
    |> Multi.run(:client_id, fn _, _ -> ClientResolver.resolve(attrs, client_opts) end)
    |> Multi.run(:cart, fn _, _ ->
      CartGuard.acquire(attrs["cart_id"], attrs["branch_id"], nil, opts)
    end)
    |> Multi.run(:certificate, fn _, %{cart: cart} ->
      CertificateReward.prepare(cart, proof)
    end)
    |> Multi.run(:fulfillment, fn _, %{cart: cart} ->
      if opts[:channel] || opts[:crm] do
        {:ok, :external}
      else
        case Delivest.Fulfillment.check(cart.branch_id, attrs["fulfillment_type"] || "dine_in") do
          :ok -> {:ok, :enabled}
          error -> error
        end
      end
    end)
    |> Multi.run(:client_order_lock, fn repo, %{cart: cart, client_id: id} ->
      if id && Keyword.get(opts, :source, "app") == "app" do
        Ecto.Adapters.SQL.query!(
          repo,
          "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
          ["first-order:#{cart.branch_id}:#{id}"]
        )
      end

      {:ok, :locked}
    end)
    |> Multi.run(:priced_at, fn _, _ -> {:ok, DateTime.utc_now(:second)} end)
    |> Multi.run(:pricing, fn _, %{cart: cart, client_id: id, priced_at: now} ->
      pricing.(
        cart,
        attrs
        |> Map.put("source", Keyword.get(opts, :source, "app"))
        |> Map.put("_checkout_platform", checkout_platform(opts))
        |> Map.put("_pricing_now", now)
        |> Map.put("_authenticated_client_id", Keyword.get(opts, :authenticated_client_id)),
        id
      )
    end)
    |> Multi.run(:stops, fn _, %{pricing: pricing, cart: cart} ->
      StopGuard.check(cart.branch_id, pricing, opts)
    end)
    |> Multi.run(:delivery, fn _, %{pricing: pricing, cart: cart} ->
      DeliveryFee.run_with_quote(cart.branch_id, attrs, pricing, opts)
    end)
    |> Multi.run(:timing, fn _, changes -> check_timing(changes, attrs, opts) end)
    |> Multi.run(:pricing_snapshot, fn _,
                                       %{
                                         cart: cart,
                                         client_id: id,
                                         pricing: pricing,
                                         delivery: delivery,
                                         priced_at: now
                                       } ->
      owner =
        if opts[:public_guest],
          do: PricingSnapshot.guest_owner(cart.session_id),
          else: opts[:authenticated_client_id] || id

      {:ok, PricingSnapshot.from_pricing(cart, pricing, delivery, owner_id: owner, now: now)}
    end)
    |> Multi.run(:lines, fn _, %{pricing: pricing} -> Lines.from_pricing(pricing) end)
    |> Multi.run(:payable, fn _, %{pricing_snapshot: snapshot} ->
      if opts[:online] && snapshot.total <= 0,
        do: {:error, :payment_amount_changed},
        else: {:ok, :payable}
    end)
    |> Multi.run(:confirmed_payment_total, fn _, %{pricing_snapshot: snapshot} ->
      PricingSnapshot.confirm(snapshot, opts[:confirmed_payment_total])
    end)
    |> Multi.run(:number, fn repo, %{cart: cart} -> OrderNumber.next(repo, cart.branch_id) end)
    |> Multi.run(:analytics_cutoff, fn _, _ -> {:ok, OrderReceipts.cutoff()} end)
    |> Multi.insert(:order, &build(attrs, &1, opts))
    |> Multi.run(:certificate_export, fn _, %{order: order} ->
      CertificateReward.verify_order(order, proof)
    end)
    |> Multi.run(:analytics_receipts, fn _, %{order: order, analytics_cutoff: as_of_at} ->
      OrderReceipts.capture(order, opts, as_of_at)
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
      created(repo, order, opts[:actor] || if(opts[:channel], do: :channel))
    end)
    |> Multi.run(:advanced, fn repo, %{order: order} -> advance(repo, order, opts[:advance]) end)
    |> Multi.run(:redemptions, fn _, %{order: order, pricing: pricing} ->
      Promo.redeem(order, pricing)
    end)
    |> Multi.run(:detached_cart, fn _, %{cart: cart} -> Carts.detach_after_checkout(cart) end)
  end

  defp check_timing(
         %{pricing: pricing, cart: cart, delivery: delivery, priced_at: now},
         attrs,
         opts
       ) do
    cook_by = attrs["cook_by"]
    scheduled? = cook_by not in [nil, ""]

    if opts[:crm] || opts[:channel] || (scheduled? && opts[:source] not in [nil, "app"]) do
      {:ok, nil}
    else
      items =
        Enum.map(pricing.lines, fn line ->
          product = Map.get(pricing.products, line.product_id)

          %{
            product_id: line.product_id,
            category_id: product && product.category_id,
            quantity: line.quantity
          }
        end)

      fulfillment = if attrs["fulfillment_type"] == "delivery", do: :delivery, else: :pickup
      timing = OrderTiming.estimate(cart.branch_id, fulfillment, items, delivery.minutes, now)
      schedule_opts = Keyword.merge(opts, now: now, lead_minutes: timing.total_minutes)

      with {:ok, accepted} <- ScheduleGuard.validate(cart.branch_id, cook_by, schedule_opts) do
        {:ok, %{cook_by: accepted, estimate: if(scheduled?, do: nil, else: timing)}}
      end
    end
  end

  defp check_idempotency(repo, attrs, %{owner: owner, key: key, fingerprint: fingerprint}, opts) do
    branch_id = attrs["branch_id"]
    lock_key = Enum.join([owner, branch_id, key], ":")

    Ecto.Adapters.SQL.query!(repo, "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      lock_key
    ])

    case repo.one(
           from o in Order,
             where:
               o.idempotency_owner == ^owner and o.branch_id == ^branch_id and
                 o.idempotency_key == ^key,
             preload: [items: :modifiers]
         ) do
      %Order{idempotency_fingerprint: ^fingerprint} = order ->
        {:ok, {:replay, order}}

      %Order{} ->
        {:error, :idempotency_conflict}

      nil ->
        case opts[:preflight] do
          nil ->
            {:ok, :fresh}

          preflight ->
            case preflight.() do
              :ok -> {:ok, :fresh}
              error -> error
            end
        end
    end
  end

  defp online_attrs(attrs, true), do: Map.delete(attrs, "payment_method")
  defp online_attrs(attrs, _online), do: attrs

  defp created(_repo, %Order{awaiting_payment: true}, _actor), do: {:ok, nil}
  defp created(repo, order, actor), do: OrderEvents.created(repo, order, actor)

  defp collect(_repo, _order, nil), do: {:ok, nil}
  defp collect(repo, order, by), do: Payments.collect(repo, order, by)

  defp advance(_repo, order, nil), do: {:ok, order}

  defp advance(repo, order, {to, by}) do
    with {:ok, %{order: order}} <- StatusChange.apply(repo, order, to, by), do: {:ok, order}
  end

  defp track(result, opts) do
    actor = Keyword.get_lazy(opts, :actor, fn -> customer(result) end)
    Audit.track(result, actor, "order.created")
  end

  defp customer({:ok, %Order{client: client}}), do: client
  defp customer(_result), do: nil

  defp build(attrs, changes, opts) do
    %Order{guest_session_access: opts[:guest_session_access] == true}
    |> Assembler.changeset(own_attrs(attrs, changes), changes)
    |> Order.source_changeset(Keyword.get(opts, :source, "app"))
    |> Order.checkout_platform_changeset(opts[:mobile_session], opts[:public_checkout])
    |> Ecto.Changeset.put_change(:mobile_campaign_notification_id, mobile_campaign(changes, opts))
    |> then(&if(opts[:customer], do: Order.customer_changeset(&1, opts[:customer]), else: &1))
    |> then(&if(opts[:channel], do: Order.channel_changeset(&1, opts[:channel]), else: &1))
    |> then(&if(opts[:crm], do: Order.crm_changeset(&1, opts[:crm]), else: &1))
    |> then(&if(opts[:paid_online], do: Order.paid_online_changeset(&1), else: &1))
    |> then(&if(opts[:online], do: Order.awaiting_payment_changeset(&1), else: &1))
    |> then(
      &if(opts[:idempotency], do: Order.idempotency_changeset(&1, opts[:idempotency]), else: &1)
    )
  end

  defp mobile_campaign(%{cart: cart, analytics_cutoff: at}, opts) do
    if opts[:public_checkout] do
      Delivest.Mobile.Campaigns.recent_open(opts[:authenticated_client_id], cart.branch_id, at)
    end
  end

  defp checkout_platform(opts) do
    cond do
      match?(%Delivest.Mobile.Session{}, opts[:mobile_session]) -> :android
      opts[:public_checkout] -> :web
      true -> nil
    end
  end

  defp cash_given(%{"cash_given" => value}) when is_integer(value) and value > 0, do: value

  defp cash_given(%{"cash_given" => value}) when is_binary(value) do
    case Integer.parse(value) do
      {amount, ""} when amount > 0 -> amount
      _invalid -> nil
    end
  end

  defp cash_given(_attrs), do: nil

  defp own_attrs(attrs, %{number: number, cart: cart}) do
    attrs
    |> Map.merge(%{
      "number" => number.number,
      "daily_number" => number.daily_number,
      "business_date" => number.business_date
    })
    |> Map.put_new("staff_id", cart.staff_id)
  end
end
