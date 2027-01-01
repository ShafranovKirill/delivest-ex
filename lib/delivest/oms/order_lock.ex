defmodule Delivest.Oms.OrderLock do
  alias Delivest.{Couriers, Payments}
  alias Delivest.Integrations.Crm
  alias Delivest.Oms.Order

  @changes [:items, :address, :time, :payment_method, :comment]
  @swappable [:cash, :card_offline]
  @capabilities %{
    items: :update_items,
    address: :update_address,
    time: :update_time,
    payment_method: :update_payments,
    comment: :update_comment
  }
  @fields %{
    "items" => :items,
    "address" => :address,
    "fulfillment_type" => :address,
    "cook_by" => :time,
    "payment_method" => :payment_method,
    "comment" => :comment
  }

  def changes, do: @changes

  def editable(%Order{} = order) do
    facts = facts(order, Payments.list(order.id))

    case Enum.find(@changes, &(policy(order, &1, facts) == :ok)) do
      nil -> policy(order, :comment, facts)
      _change -> :ok
    end
  end

  def allowed(%Order{} = order) do
    facts = facts(order, Payments.list(order.id))
    Enum.filter(@changes, &(policy(order, &1, facts) == :ok))
  end

  @doc "Whether the order detail view can switch between cash and card on delivery."
  def payment_method_switchable?(%Order{payment_method: method, payments: payments} = order)
      when method in @swappable and is_list(payments) do
    other = if method == :cash, do: :card_offline, else: :cash
    policy(order, {:payment_method, other}, facts(order, payments)) == :ok
  end

  def payment_method_switchable?(%Order{}), do: false

  def check(%Order{} = order, change),
    do: policy(order, change, facts(order, Payments.list(order.id)))

  def check_changes(%Order{} = old, %Order{} = new, changed_fields) do
    facts = facts(old, Payments.list(old.id))

    changed_fields
    |> Enum.map(&Map.get(@fields, to_string(&1)))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.find_value(:ok, fn change ->
      case policy(old, payment_change(change, new), facts) do
        :ok -> nil
        error -> error
      end
    end)
  end

  def revert(%Order{} = order) do
    if Couriers.handed_over?(order) do
      revert_policy(order, %{handed_over: true})
    else
      payments = Payments.list(order.id)

      revert_policy(order, %{
        handed_over: false,
        locked_payment: locked_payment?(payments),
        refunded: refunded?(payments)
      })
    end
  end

  defp revert_policy(_order, %{handed_over: true}), do: {:error, :handed_to_courier}

  defp revert_policy(%Order{status: :completed}, %{locked_payment: true}),
    do: {:error, :paid}

  defp revert_policy(%Order{status: :cancelled}, %{refunded: true}),
    do: {:error, :refunded}

  defp revert_policy(_order, _facts), do: :ok

  defp payment_change(:payment_method, %Order{payment_method: to}), do: {:payment_method, to}
  defp payment_change(change, _order), do: change

  defp policy(%Order{status: status}, _change, _payments) when status in [:completed, :cancelled],
    do: {:error, :order_finished}

  defp policy(%Order{awaiting_payment: true}, change, _payments) when change != :comment,
    do: {:error, :awaiting_payment}

  defp policy(%Order{points_spent: points}, :items, _payments) when points > 0,
    do: {:error, :with_points}

  defp policy(%Order{channel: %{}}, change, _payments) when change != :comment,
    do: {:error, :channel_order}

  defp policy(%Order{crm: %{}} = order, change, facts) do
    if facts.crm_managed and
         not Map.fetch!(facts.capabilities, kind(change)) do
      {:error, :crm_order}
    else
      by_state(order, change, facts)
    end
  end

  defp policy(order, change, facts), do: by_state(order, change, facts)

  defp by_state(_order, :comment, _facts), do: :ok

  defp by_state(%Order{status: :delivering} = order, {:payment_method, to}, facts) do
    if order.payment_method in @swappable and to in @swappable,
      do: by_payments({:payment_method, to}, facts),
      else: {:error, :with_courier}
  end

  defp by_state(%Order{status: :delivering}, _change, _payments), do: {:error, :with_courier}
  defp by_state(%Order{status: :ready}, :time, _payments), do: {:error, :order_ready}
  defp by_state(_order, change, facts), do: by_payments(change, facts)

  defp by_payments(change, facts) when change == :payment_method or is_tuple(change) do
    if facts.paid, do: {:error, :paid}, else: :ok
  end

  defp by_payments(_change, _payments), do: :ok

  defp facts(order, payments) do
    managed = match?(%{}, order.crm) and Crm.effective_managed?(order)

    allowed_capabilities =
      case order.crm do
        %{provider: provider} when managed -> Crm.capabilities(provider)
        _ -> []
      end

    capabilities =
      Map.new(@capabilities, fn {kind, capability} ->
        {kind, capability in allowed_capabilities}
      end)

    %{paid: paid?(payments), crm_managed: managed, capabilities: capabilities}
  end

  defp kind({change, _value}), do: change
  defp kind(change), do: change

  defp paid?(payments),
    do: Enum.any?(payments, &(&1.status == :paid and &1.method != :aggregator))

  defp locked_payment?(payments) do
    Enum.any?(payments, fn payment ->
      payment.status == :paid and payment.method in [:cash, :card] and
        not Payments.reopenable?(payment)
    end)
  end

  defp refunded?(payments),
    do: Enum.any?(payments, fn p -> Enum.any?(p.refunds || [], &(&1.status == :succeeded)) end)
end
