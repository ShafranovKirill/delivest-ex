defmodule Delivest.Oms.Orders.Create do
  import Ecto.Query

  alias Delivest.Audit
  alias Delivest.Oms.{Order, OrderEvents}
  alias Delivest.Oms.Order.OrderNumber
  alias Delivest.Oms.OrderTiming
  alias Delivest.Oms.Orders.{Assembler, ScheduleGuard, StatusChange}
  alias Ecto.Multi

  # These entries are composed by Checkout.Transaction inside its single Multi.
  def client_order_lock(repo, cart, id, opts) do
    if id && Keyword.get(opts, :source, "app") == "app" do
      Ecto.Adapters.SQL.query!(
        repo,
        "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
        ["first-order:#{cart.branch_id}:#{id}"]
      )
    end

    {:ok, :locked}
  end

  def next_number(repo, cart), do: OrderNumber.next(repo, cart.branch_id)
  def insert(multi, attrs, opts), do: Multi.insert(multi, :order, &build(attrs, &1, opts))

  def check_timing(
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

  def check_idempotency(repo, attrs, %{owner: owner, key: key, fingerprint: fingerprint}, opts) do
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

  def created(_repo, %Order{awaiting_payment: true}, _actor), do: {:ok, nil}
  def created(repo, order, actor), do: OrderEvents.created(repo, order, actor)

  def advance(_repo, order, nil), do: {:ok, order}

  def advance(repo, order, {to, by}) do
    with {:ok, %{order: order}} <- StatusChange.apply(repo, order, to, by), do: {:ok, order}
  end

  def track(result, opts) do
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

  def checkout_platform(opts) do
    cond do
      match?(%Delivest.Mobile.Session{}, opts[:mobile_session]) -> :android
      opts[:public_checkout] -> :web
      true -> nil
    end
  end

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
