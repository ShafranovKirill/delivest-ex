defmodule Delivest.Fiscal.OrderSubscriber do
  @behaviour Delivest.Events.Subscriber

  import Ecto.Query

  alias Delivest.Fiscal
  alias Delivest.Fiscal.{BranchSettings, Receipt}
  alias Delivest.Identity.Staff
  alias Delivest.Oms.Order
  alias Delivest.Payments.Payment
  alias Delivest.Repo

  @impl true
  def key, do: :fiscal

  @impl true
  def events, do: ["order.status_changed", "order.payment_changed"]

  @impl true
  def handle(%{payload: %{"to" => "completed"} = payload} = event) do
    with false <- Map.get(payload, "reverted", false),
         %Order{deleted_at: nil, channel: nil, crm: nil} = order <-
           Repo.get(Order, event.aggregate_id),
         true <- Fiscal.globally_enabled?(),
         %BranchSettings{mode: :own, enabled: true} = settings <- Fiscal.settings(order.branch_id) do
      if awaiting_prepayment?(order) do
        {:error, :prepayment_receipt_pending}
      else
        case payments(order, settings) do
          [] ->
            :ok

          payments ->
            with {:ok, _receipt} <- Fiscal.issue(order, payments, cashier: cashier(event.actor)),
                 do: :ok
        end
      end
    else
      _skip -> :ok
    end
  end

  def handle(%{payload: %{"change" => "paid", "method" => "online", "payment_id" => id}} = event) do
    with %Order{deleted_at: nil, channel: nil, crm: nil} = order <-
           Repo.get(Order, event.aggregate_id),
         true <- Fiscal.globally_enabled?(),
         %BranchSettings{mode: :own, enabled: true} <- Fiscal.settings(order.branch_id),
         %Payment{status: :paid} = payment <- Repo.get(Payment, id),
         true <- payment_matches_event?(payment, order, event),
         false <- prepaid?(order) do
      with {:ok, _receipt} <- Fiscal.issue(order, [payment], stage: :full_prepayment), do: :ok
    else
      _skip -> :ok
    end
  end

  def handle(_event), do: :ok

  defp payment_matches_event?(payment, order, event) do
    payment.order_id == order.id and payment.branch_id == order.branch_id and
      event.payload["amount"] in [nil, payment.amount]
  end

  defp awaiting_prepayment?(order) do
    Repo.exists?(
      from(p in Payment,
        where:
          p.order_id == ^order.id and p.provider == "yookassa" and p.status == :paid and
            is_nil(p.fiscalized_by)
      )
    )
  end

  def payments(%Order{} = order, %BranchSettings{} = settings) do
    if issued?(order) do
      []
    else
      from(p in Payment,
        where: p.order_id == ^order.id and p.status == :paid,
        where:
          (p.method in [:cash, :card] and is_nil(p.fiscalized_by) and
             (is_nil(p.provider) or p.provider != "yandex_delivery")) or
            (p.method == :online and p.fiscalized_by == :us)
      )
      |> Repo.all()
      |> Enum.reject(&terminal?(&1, order, settings))
    end
  end

  defp prepaid?(order),
    do:
      Repo.exists?(
        from(r in Receipt,
          where:
            r.order_id == ^order.id and r.kind == :sell and r.stage == :full_prepayment and
              r.status != :fail
        )
      )

  defp issued?(order),
    do:
      Repo.exists?(
        from(r in Receipt,
          where:
            r.order_id == ^order.id and r.kind == :sell and r.stage == :full_payment and
              r.status != :fail
        )
      )

  defp terminal?(%Payment{method: :card}, %Order{fulfillment_type: :delivery}, %{
         courier_card: :terminal
       }),
       do: true

  defp terminal?(_payment, _order, _settings), do: false

  defp cashier(%{"kind" => kind, "id" => id}) when kind in ["staff", "courier"] do
    case Repo.get(Staff, id) do
      %Staff{name: name} -> name
      _ -> nil
    end
  end

  defp cashier(_actor), do: nil
end
