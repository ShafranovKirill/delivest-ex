defmodule Delivest.Events.DeliverWorker do
  use Oban.Worker,
    queue: :events,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:event_id, :subscriber]]

  require Logger
  import Ecto.Query

  alias Delivest.Events.{Delivery, Event, Registry}
  alias Delivest.Oms.Order
  alias Delivest.Oms.Orders.Notifier
  alias Delivest.Payments.{CaptureAttempt, OrderSubscriber}
  alias Delivest.Repo

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: min(trunc(:math.pow(2, attempt)) * 5, 1800)

  @impl Oban.Worker
  def timeout(%Oban.Job{args: %{"subscriber" => "payments"}}), do: CaptureAttempt.worker_timeout()
  def timeout(_job), do: 15_000

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"event_id" => id, "subscriber" => key}}) do
    case Registry.fetch(key) do
      {:ok, module} -> deliver(id, key, module)
      {:error, reason} -> {:cancel, reason}
    end
  end

  defp deliver(id, key, module) do
    result = delivery_transaction(id, key, &prepare_delivery(module, &1))

    case result do
      {:ok, {:capture, attempt, settings, mode}} ->
        remote = CaptureAttempt.request(attempt, settings, mode)

        case delivery_transaction(id, key, &CaptureAttempt.finish(&1, attempt, remote), 15_000) do
          {:ok, :continue} ->
            deliver(id, key, module)

          other ->
            CaptureAttempt.release_claim(attempt)
            delivery_result(other, id, key, module)
        end

      {:ok, {:release, claim, settings}} ->
        deliver_release(id, key, module, claim, settings)

      {:ok, :continue} ->
        deliver(id, key, module)

      other ->
        delivery_result(other, id, key, module)
    end
  end

  defp deliver_release(id, key, module, claim, settings) do
    remote = OrderSubscriber.request_release(claim, settings)

    case delivery_transaction(id, key, &OrderSubscriber.finish_release(&1, claim, remote), 15_000) do
      {:ok, :continue} -> deliver(id, key, module)
      other -> delivery_result(other, id, key, module)
    end
  end

  defp delivery_transaction(id, key, handler, timeout \\ nil) do
    Repo.transaction(
      fn ->
        # Remote payment requests run between delivery transactions.
        Repo.query!("SET LOCAL statement_timeout = '175s'")
        Repo.query!("SET LOCAL idle_in_transaction_session_timeout = '175s'")

        case Repo.get(Event, id) do
          nil -> Repo.rollback(:event_not_found)
          event -> locked_delivery(event, key, handler)
        end
      end,
      timeout: timeout || if(key == "payments", do: CaptureAttempt.worker_timeout(), else: 15_000)
    )
  end

  defp prepare_delivery(OrderSubscriber, event), do: OrderSubscriber.prepare_delivery(event)
  defp prepare_delivery(module, event), do: module.handle(event)

  defp delivery_result(result, id, key, module) do
    case result do
      {:ok, {:delivered, event}} ->
        notify_after_commit(module, event, key)
        report_delivery(event, key)
        :ok

      {:ok, :already_done} ->
        invalidate_delivered_order(id)
        :ok

      {:ok, :busy} ->
        {:snooze, 5}

      {:error, {:cancel, reason}} ->
        {:cancel, reason}

      {:ok, {:retry, reason}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp invalidate_delivered_order(event_id) do
    case Repo.get(Event, event_id) do
      %Event{aggregate_type: "order", aggregate_id: order_id} ->
        if order = Repo.get(Order, order_id),
          do: Notifier.publish({:ok, order}, [:order, :updated])

      _ ->
        :ok
    end
  end

  defp locked_delivery(event, key, handler) do
    lock_key = "#{event.aggregate_type}:#{event.aggregate_id}:#{key}"

    %{rows: [[locked?]]} =
      Repo.query!("SELECT pg_try_advisory_xact_lock(hashtextextended($1, 0))", [lock_key])

    if locked? do
      delivery =
        Repo.get_by(Delivery, event_id: event.id, subscriber: key) ||
          bridge_legacy_delivery(event, key)

      case delivery.status do
        status when status in ["delivered", "resolved"] ->
          :already_done

        "blocked" ->
          Repo.rollback({:cancel, :delivery_blocked})

        "pending" ->
          if predecessor_pending?(event, key) do
            :busy
          else
            case handler.(event) do
              :ok -> acknowledge(event, key)
              {:capture, _, _, _} = capture -> capture
              {:release, _, _} = release -> release
              {:retry, _} = error -> error
              result when result in [:busy, :continue] -> result
              {:ok, _} -> acknowledge(event, key)
              {:cancel, reason} -> Repo.rollback({:cancel, reason})
              {:error, reason} -> Repo.rollback(reason)
            end
          end
      end
    else
      :busy
    end
  end

  defp bridge_legacy_delivery(event, key) do
    now = DateTime.utc_now()

    Repo.insert!(
      %Delivery{
        event_id: event.id,
        subscriber: key,
        status: "pending",
        inserted_at: now,
        updated_at: now
      },
      on_conflict: :nothing
    )

    Repo.get_by!(Delivery, event_id: event.id, subscriber: key)
  end

  defp predecessor_pending?(event, key) do
    Repo.exists?(
      from d in Delivery,
        join: earlier in Event,
        on: earlier.id == d.event_id,
        where: d.subscriber == ^key and d.status in ["pending", "blocked"],
        where: earlier.aggregate_type == ^event.aggregate_type,
        where: earlier.aggregate_id == ^event.aggregate_id and earlier.sequence < ^event.sequence
    )
  end

  defp acknowledge(event, key) do
    now = DateTime.utc_now()

    {1, _} =
      Repo.update_all(
        from(d in Delivery,
          where: d.event_id == ^event.id and d.subscriber == ^key and d.status == "pending"
        ),
        set: [status: "delivered", delivered_at: now, updated_at: now]
      )

    {:delivered, event}
  end

  defp report_delivery(event, key) do
    lag = DateTime.diff(DateTime.utc_now(), event.inserted_at, :millisecond)

    :telemetry.execute(
      [:delivest, :outbox, :delivered],
      %{count: 1, lag: lag},
      %{subscriber: to_string(key)}
    )
  end

  defp notify_after_commit(module, event, key) do
    if function_exported?(module, :after_commit, 1) do
      try do
        case module.after_commit(event) do
          :ok -> :ok
          _other -> Logger.error("post-commit notification failed for #{key} event #{event.id}")
        end
      rescue
        _error -> Logger.error("post-commit notification raised for #{key} event #{event.id}")
      catch
        kind, _reason ->
          Logger.error("post-commit notification failed (#{kind}) for #{key} event #{event.id}")
      end
    end
  end
end
