defmodule Delivest.Integrations.Frontpad.ReconciliationWorker do
  use Oban.Worker,
    queue: :polling,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:order_id],
      states: [:scheduled, :available, :executing, :retryable]
    ]

  use Gettext, backend: DelivestWeb.Gettext

  import Ecto.Query

  alias Delivest.{Audit, Repo}
  alias Delivest.Integrations.{Frontpad, Journal}
  alias Delivest.Integrations.Crm.{Lookup, Throttle}
  alias Delivest.Integrations.Frontpad.{Api, ReconciliationScheduler, StatusCodes}
  alias Delivest.Oms
  alias Delivest.Oms.{Order, OrderDeadline}
  alias Delivest.Oms.Orders.Notifier
  alias Delivest.Payments.Payment

  @not_ready [:created, :accepted, :preparing]
  @system_codes %{"новый" => "1", "выполнен" => "10", "списан" => "11"}
  @known_names %{
    "подтвержден" => :accepted,
    "в производстве" => :preparing,
    "произведен" => :ready,
    "в пути" => :delivering
  }
  @fields %{
    "overdue" => :frontpad_overdue_checked_at,
    "closing" => :frontpad_closing_checked_at
  }

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: reconcile_due(args, DateTime.utc_now(:second))

  def reconcile_due(%{"order_id" => order_id, "mode" => mode}, now) do
    with {:ok, field} <- Map.fetch(@fields, mode),
         %Order{} = order <- Repo.get(Order, order_id),
         {:ok, info} <- Lookup.branch_info(order.branch_id),
         minutes = OrderDeadline.delivery_minutes(order.branch_id),
         true <- ReconciliationScheduler.due?(order, info, mode, now, minutes) do
      settings = info.crm.frontpad

      case fetch_status(order, settings) do
        {:error, {:throttled, wait_ms}} -> {:snooze, max(1, ceil(wait_ms / 1000))}
        result -> reconcile(order, info, mode, field, minutes, now, result)
      end
    else
      _ -> :ok
    end
  end

  def reconcile_due(_args, _now), do: :ok

  defp fetch_status(order, settings) do
    Throttle.run(Frontpad.rate_limit(settings), fn ->
      Journal.scope([branch_id: order.branch_id, order_id: order.id], fn ->
        Api.get_status(settings.api_key, order.crm.external_id)
      end)
    end)
  end

  defp reconcile(order, info, mode, field, minutes, checked_at, result) do
    {status, code} = remote_status(result, info.crm.frontpad.statuses)
    {target, outcome} = decision(order, status, mode, result)

    check = fn _repo, locked ->
      with {:ok, current} <- Lookup.branch_info(locked.branch_id),
           true <- current.crm == info.crm,
           true <- same_order?(order, locked),
           true <- ReconciliationScheduler.due?(locked, current, mode, checked_at, minutes) do
        {:ok, :ready}
      else
        _ -> {:error, :order_changed}
      end
    end

    attrs = Map.put(alert_attrs(order, outcome), field, checked_at)
    reason = reason(outcome)

    case advance(order, target, attrs, reason, check) do
      {:ok, updated} ->
        record(updated, mode, status, code, outcome)

      {:error, reason}
      when reason in [
             :payment_needs_review,
             :online_payment_not_captured,
             :online_payment_amount_mismatch
           ] ->
        attrs = Map.put(alert_attrs(order, :payment_needs_review), field, checked_at)

        case advance(order, order.status, attrs, nil, check) do
          {:ok, updated} -> record(updated, mode, status, code, :payment_needs_review)
          {:error, :order_changed} -> :ok
          error -> error
        end

      {:error, :order_changed} ->
        :ok

      error ->
        error
    end
  end

  defp advance(%Order{status: status} = order, status, attrs, _reason, check) do
    Notifier.with_commit_notifications(fn ->
      Repo.transact(fn ->
        with %Order{} = locked <-
               Repo.one(from(o in Order, where: o.id == ^order.id, lock: "FOR UPDATE")),
             {:ok, :ready} <- check.(Repo, locked) do
          Oms.update_order_crm(locked, attrs)
        else
          nil -> {:error, :order_changed}
          error -> error
        end
      end)
    end)
  end

  defp advance(order, target, attrs, reason, check) do
    Oms.advance_order(order, target, :crm,
      with: &Order.crm_changeset(&1, attrs),
      precondition: fn repo, locked ->
        with {:ok, :ready} <- check.(repo, locked),
             false <- payment_needs_review?(repo, locked, target) do
          {:ok, :ready}
        else
          true -> {:error, :payment_needs_review}
          error -> error
        end
      end,
      settle_on_completion: false,
      reason: reason,
      attrs: %{cancel_reason: :other, cancel_note: reason}
    )
  end

  defp same_order?(order, locked) do
    order.status == locked.status and order.cook_by == locked.cook_by and
      order.awaiting_payment == locked.awaiting_payment and order.crm == locked.crm
  end

  defp payment_needs_review?(_repo, %{awaiting_payment: true}, _target), do: true

  defp payment_needs_review?(repo, order, target) do
    statuses = if target == :cancelled, do: [:paid, :authorized], else: [:authorized]

    repo.all(
      from(p in Payment,
        where: p.order_id == ^order.id,
        where:
          p.status in ^statuses or
            (p.status == :pending and p.method in [:online, :sbp]),
        select: p.id,
        lock: "FOR UPDATE"
      )
    ) != []
  end

  defp remote_status({:ok, %{status: name, code: code}}, statuses) do
    name = normalized_name(name)
    name_code = Map.get(@system_codes, name)
    name_status = Map.get(@known_names, name)

    case code || name_code do
      nil ->
        {name_status, nil}

      known_code ->
        status = StatusCodes.status_for(statuses, known_code)
        status = if known_code == "1", do: status || :created, else: status

        if (name_code && name_code != known_code) || (name_status && name_status != status),
          do: {nil, known_code},
          else: {status, known_code}
    end
  end

  defp remote_status(_result, _statuses), do: {nil, nil}

  defp normalized_name(name) when is_binary(name),
    do: name |> String.trim() |> String.downcase() |> String.replace("ё", "е")

  defp normalized_name(_name), do: nil

  defp decision(_order, :completed, _mode, _result), do: {:completed, :completed}

  defp decision(%{status: local}, :cancelled, _mode, _result) when local in @not_ready,
    do: {:cancelled, :cancelled_in_frontpad}

  defp decision(order, :cancelled, _mode, _result), do: {order.status, :conflicting_status}

  defp decision(
         %{status: local} = order,
         status,
         "closing",
         _result
       )
       when local in @not_ready and status in @not_ready do
    closing_cancellation(order, :not_ready_at_closing)
  end

  defp decision(
         %{status: local, crm: %{external_id: external_id}} = order,
         nil,
         "closing",
         {:error, {:frontpad, "invalid_order_id"}}
       )
       when local in @not_ready do
    if Regex.match?(~r/\A[1-9][0-9]*\z/, external_id),
      do: closing_cancellation(order, :missing_in_frontpad),
      else: {local, :request_failed}
  end

  defp decision(order, nil, _mode, {:ok, _result}), do: {order.status, :unknown_status}
  defp decision(order, nil, _mode, _error), do: {order.status, :request_failed}
  defp decision(order, _status, _mode, _result), do: {order.status, :left_open}

  defp closing_cancellation(%{status: local, crm: %{remote_status: previous}}, outcome) do
    if previous in ["ready", "delivering", "completed"],
      do: {local, :conflicting_status},
      else: {:cancelled, outcome}
  end

  defp reason(:not_ready_at_closing),
    do: gettext("Frontpad confirmed the order was not ready at closing")

  defp reason(:missing_in_frontpad), do: gettext("Order not found in Frontpad at closing")
  defp reason(:cancelled_in_frontpad), do: gettext("Cancelled in CRM")
  defp reason(:completed), do: gettext("Status verified in Frontpad")
  defp reason(_outcome), do: nil

  defp alert_attrs(%{crm: %{alert: alert}}, outcome)
       when alert in [nil, ""] and
              outcome in [
                :unknown_status,
                :conflicting_status,
                :request_failed,
                :payment_needs_review
              ],
       do: %{
         alert:
           gettext(
             "Could not reconcile the order status automatically. Check the order in Frontpad."
           )
       }

  defp alert_attrs(_order, _outcome), do: %{}

  defp record(order, mode, status, code, outcome) do
    Audit.record(:system, "order.frontpad_reconciled", order,
      metadata: %{mode: mode, status: status, code: code, outcome: outcome}
    )

    :ok
  end
end
