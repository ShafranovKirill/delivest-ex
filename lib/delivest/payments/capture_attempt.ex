defmodule Delivest.Payments.CaptureAttempt do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Query

  alias Delivest.Events.Event
  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.Yookassa.Api
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Online, Payment}
  alias Delivest.Repo

  @taken [:accepted, :preparing, :ready, :delivering, :completed]
  @worker_timeout 180_000
  # A replacement may take over only after the worker's execution deadline.
  @lease_ms @worker_timeout + 5_000

  @primary_key {:payment_id, Ecto.UUID, autogenerate: false}
  schema "payment_capture_attempts" do
    field :event_id, Ecto.UUID
    field :external_id, :string
    field :amount, :integer
    field :shop_id, :string
    field :idempotency_key, :string
    field :claim_token, Ecto.UUID
    field :lease_until, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
  end

  def worker_timeout, do: @worker_timeout

  def eligible?(
        %Order{status: status, deleted_at: nil},
        %Payment{status: :authorized, provider: "yookassa", external_id: external_id}
      )
      when status in @taken and is_binary(external_id),
      do: true

  def eligible?(_order, _payment), do: false

  def pending(%Event{id: event_id}) do
    Repo.one(from(a in __MODULE__, where: a.event_id == ^event_id and is_nil(a.finished_at)))
  end

  def claim(%Event{} = event, %Payment{id: id}), do: claim_current(event, id, :new)
  def claim(%Event{} = event, %__MODULE__{payment_id: id}), do: claim_current(event, id, :pending)

  defp claim_current(event, payment_id, source) do
    {order, payment} = lock_current(event.aggregate_id, payment_id)
    settings = Yookassa.get_settings()

    attempt =
      Repo.one(from(a in __MODULE__, where: a.payment_id == ^payment_id, lock: "FOR UPDATE"))

    cond do
      source == :new and not eligible?(order, payment) ->
        :continue

      source == :pending and
          (is_nil(attempt) or attempt.event_id != event.id or not is_nil(attempt.finished_at)) ->
        :continue

      attempt != nil ->
        case take_claim(attempt, event, order, payment, settings) do
          {:capture, claimed, settings, :capture} -> {:capture, claimed, settings, :reconcile}
          result -> result
        end

      true ->
        attempt =
          Repo.insert!(%__MODULE__{
            payment_id: payment.id,
            event_id: event.id,
            external_id: payment.external_id,
            amount: payment.amount,
            shop_id: settings.shop_id,
            idempotency_key: Online.capture_key(payment)
          })

        take_claim(attempt, event, order, payment, settings)
    end
  end

  defp take_claim(%__MODULE__{finished_at: %DateTime{}}, _event, _order, _payment, _settings),
    do: {:error, :capture_request_conflict}

  defp take_claim(attempt, event, order, payment, settings) do
    now = DateTime.utc_now()

    if attempt.lease_until && DateTime.after?(attempt.lease_until, now) do
      :busy
    else
      attempt =
        attempt
        |> Ecto.Changeset.change(
          event_id: event.id,
          claim_token: Ecto.UUID.generate(),
          lease_until: DateTime.add(now, @lease_ms, :millisecond)
        )
        |> Repo.update!()

      {:capture, attempt, settings, request_mode(attempt, order, payment, settings)}
    end
  end

  defp request_mode(attempt, order, payment, settings) do
    cond do
      settings.shop_id != attempt.shop_id or not same_payment?(attempt, payment) -> :conflict
      payment.status == :paid -> :applied
      not eligible?(order, payment) -> :verify
      payment.amount != attempt.amount -> :verify_changed
      true -> :capture
    end
  end

  def request(attempt, settings, :capture) do
    Online.request_capture(settings, attempt.idempotency_key, attempt.external_id, attempt.amount)
  end

  def request(attempt, settings, mode) when mode in [:verify, :verify_changed, :reconcile] do
    case Api.get_payment(settings, attempt.external_id) do
      {:ok, %{"status" => "succeeded"}} = result ->
        result

      {:ok, %{"id" => id, "status" => "waiting_for_capture"}}
      when mode == :reconcile and id == attempt.external_id ->
        request(attempt, settings, :capture)

      {:ok, %{"id" => id, "status" => "waiting_for_capture"}}
      when mode == :verify and id == attempt.external_id ->
        :waiting_for_capture

      {:ok, %{"id" => id, "status" => "canceled"}}
      when mode == :verify and id == attempt.external_id ->
        :skip

      _ when mode == :verify_changed ->
        {:error, :capture_request_conflict}

      _ ->
        {:error, :capture_not_confirmed}
    end
  end

  def request(_attempt, _settings, :applied), do: :skip
  def request(_attempt, _settings, :conflict), do: {:error, :capture_request_conflict}

  def finish(%Event{} = event, attempt, result) do
    # Match the order -> payment -> attempt lock order used by claim_current.
    current = lock_current(event.aggregate_id, attempt.payment_id)

    case Repo.update_all(owned_claim(attempt), set: [claim_token: nil, lease_until: nil]) do
      {1, _} -> apply_result(current, attempt, result)
      {0, _} -> :busy
    end
  end

  def release_claim(attempt) do
    Repo.update_all(owned_claim(attempt), set: [claim_token: nil, lease_until: nil])
  end

  defp apply_result(_current, _attempt, {:error, reason}), do: {:retry, reason}

  defp apply_result({order, payment}, attempt, result) do
    if same_payment?(attempt, payment) do
      with :ok <- confirm(order, attempt, result) do
        Repo.update_all(
          from(a in __MODULE__, where: a.payment_id == ^attempt.payment_id),
          set: finish_updates(order, payment, result)
        )

        :continue
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    else
      {:retry, :capture_request_conflict}
    end
  end

  # A still-authorized payment may be captured after the order is re-accepted.
  defp finish_updates(
         %Order{status: status, deleted_at: nil},
         %Payment{status: :authorized},
         :waiting_for_capture
       )
       when status == :created or status in @taken,
       do: [event_id: nil]

  defp finish_updates(_order, _payment, _result), do: [finished_at: DateTime.utc_now()]

  defp confirm(_order, _attempt, status) when status in [:skip, :waiting_for_capture], do: :ok

  defp confirm(order, attempt, {:ok, remote}),
    do: Online.confirm_capture(order, attempt.external_id, remote)

  defp owned_claim(attempt) do
    from(a in __MODULE__,
      where: a.payment_id == ^attempt.payment_id,
      where: a.event_id == ^attempt.event_id and a.claim_token == ^attempt.claim_token,
      where: is_nil(a.finished_at)
    )
  end

  defp lock_current(order_id, payment_id) do
    order = Repo.one(from(o in Order, where: o.id == ^order_id, lock: "FOR UPDATE"))

    payment =
      Repo.one(
        from(p in Payment,
          where: p.order_id == ^order_id and p.id == ^payment_id,
          lock: "FOR UPDATE"
        )
      )

    {order, payment}
  end

  defp same_payment?(attempt, %Payment{provider: "yookassa", external_id: id}),
    do: id == attempt.external_id

  defp same_payment?(_attempt, _payment), do: false
end
