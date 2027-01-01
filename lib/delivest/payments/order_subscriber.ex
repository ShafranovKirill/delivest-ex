defmodule Delivest.Payments.OrderSubscriber do
  @behaviour Delivest.Events.Subscriber

  import Ecto.Query

  alias Delivest.Oms.Order
  alias Delivest.Payments
  alias Delivest.Payments.{CaptureAttempt, Online, Payment}
  alias Delivest.Repo

  @impl true
  def key, do: :payments

  @impl true
  def events, do: ["order.status_changed"]

  @impl Delivest.Events.Subscriber
  def queue, do: :payments

  @impl Delivest.Events.Subscriber
  def timeout, do: CaptureAttempt.worker_timeout()

  @impl Delivest.Events.Subscriber
  def prepare(event) do
    case prepare_delivery(event) do
      {:capture, _, _, _} = claim -> {:external, claim}
      {:release, _, _} = claim -> {:external, claim}
      result -> result
    end
  end

  @impl Delivest.Events.Subscriber
  def request({:capture, attempt, settings, mode}),
    do: CaptureAttempt.request(attempt, settings, mode)

  def request({:release, claim, settings}), do: request_release(claim, settings)

  @impl Delivest.Events.Subscriber
  def finish(event, {:capture, attempt, _settings, _mode}, result),
    do: CaptureAttempt.finish(event, attempt, result)

  def finish(event, {:release, claim, _settings}, result),
    do: finish_release(event, claim, result)

  @impl Delivest.Events.Subscriber
  def abort({:capture, attempt, _settings, _mode}), do: CaptureAttempt.release_claim(attempt)
  def abort({:release, _claim, _settings}), do: :ok

  @impl true
  def handle(%{payload: %{"to" => "completed", "settle_on_completion" => false}}), do: :ok

  def handle(event) do
    case Repo.get(Order, event.aggregate_id) do
      %Order{deleted_at: nil} = order -> order |> payments() |> run(order)
      _order -> :ok
    end
  end

  def prepare_delivery(event) do
    case CaptureAttempt.pending(event) do
      %CaptureAttempt{} = attempt -> CaptureAttempt.claim(event, attempt)
      nil -> prepare_current(event)
    end
  end

  defdelegate request_release(claim, settings), to: Online
  defdelegate finish_release(event, claim, result), to: Online

  defp prepare_current(%{payload: %{"to" => "completed", "settle_on_completion" => false}}),
    do: :ok

  defp prepare_current(event) do
    case Repo.get(Order, event.aggregate_id) do
      %Order{deleted_at: nil, status: :cancelled} = order ->
        payments = payments(order)

        case Enum.find(payments, fn payment ->
               payment.status == :cancelled and payment.details["released"] != true and
                 get_in(payment.details, ["release_intent", "pending_event_id"]) != event.id
             end) do
          nil ->
            payments
            |> Enum.reject(&(&1.status == :cancelled))
            |> run(order)

          payment ->
            Online.prepare_release(event, payment)
        end

      %Order{deleted_at: nil} = order ->
        case Enum.find(payments(order), &CaptureAttempt.eligible?(order, &1)) do
          nil -> :ok
          payment -> CaptureAttempt.claim(event, payment)
        end

      _order ->
        :ok
    end
  end

  defp payments(order) do
    Repo.all(
      from(p in Payment,
        where: p.order_id == ^order.id and p.provider == "yookassa" and not is_nil(p.external_id),
        order_by: [asc: p.inserted_at, asc: p.id]
      )
    )
  end

  defp run(payments, order) do
    Enum.reduce_while(payments, :ok, fn payment, :ok ->
      case step(order, payment) do
        :ok -> {:cont, :ok}
        {:ok, _value} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp step(%Order{status: :cancelled}, %Payment{status: :cancelled} = payment),
    do: Payments.cancel_online(payment)

  defp step(%Order{status: :cancelled}, %Payment{status: :paid, method: :online} = payment) do
    case Payments.refund_left(payment) do
      left when left > 0 -> Payments.refund(payment, left, %{reason: "order cancelled"})
      _none -> :ok
    end
  end

  defp step(order, payment) do
    if CaptureAttempt.eligible?(order, payment),
      do: Payments.capture_online(order, payment),
      else: :ok
  end
end
