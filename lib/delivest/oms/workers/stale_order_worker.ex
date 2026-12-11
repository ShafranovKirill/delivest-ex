defmodule Delivest.Oms.Workers.StaleOrderWorker do
  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query

  require Logger

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.LocalTime
  alias Delivest.Oms.{Order, OrderFlow, Orders}
  alias Delivest.Payments.Payment
  alias Delivest.Repo

  @weekdays ~w(monday tuesday wednesday thursday friday saturday sunday)
  @page_size 100
  @not_ready [:created, :accepted, :preparing]
  @unaccepted_reason "Истёк срок принятия"
  @not_ready_reason "Заказ не готов к закрытию филиала"

  @impl Oban.Worker
  def perform(_job) do
    closed = close_past_days()

    if closed.cancelled > 0,
      do: Logger.info("cancelled #{closed.cancelled} orders not ready at branch closing")

    {:ok, closed}
  end

  @spec close_past_days(DateTime.t()) :: %{completed: 0, cancelled: non_neg_integer()}
  def close_past_days(now \\ DateTime.utc_now()) do
    close_page(now, nil, %{completed: 0, cancelled: 0})
  end

  def review_due?(order, info, now \\ DateTime.utc_now())

  def review_due?(%Order{} = order, %BranchInfo{} = info, now) do
    OrderFlow.active?(order) and
      (order.status != :created or order.awaiting_payment or protected_payment?(order.payments)) and
      expired?(closing_deadline(info, order), now)
  end

  def review_due?(_order, _info, _now), do: false

  defp protected_payment?(payments) when is_list(payments) do
    Enum.any?(payments, fn payment ->
      payment.status in [:paid, :authorized] or
        (payment.status == :pending and payment.method in [:online, :card, :sbp])
    end)
  end

  defp protected_payment?(_payments), do: false

  defp close_page(now, cursor, counts) do
    query =
      from o in Order,
        where:
          o.status in @not_ready and is_nil(o.deleted_at) and
            not o.awaiting_payment and o.inserted_at < ^now,
        order_by: [asc: o.id],
        limit: @page_size

    orders =
      if(cursor, do: where(query, [o], o.id > ^cursor), else: query)
      |> Repo.all()

    counts = Enum.reduce(orders, counts, &cancel_expired(&1, &2, now))

    if length(orders) == @page_size,
      do: close_page(now, List.last(orders).id, counts),
      else: counts
  end

  defp cancel_expired(order, counts, now) do
    {attrs, reason} = cancellation(order.status)

    case Orders.advance_order(order, :cancelled, :system,
           attrs: attrs,
           reason: reason,
           with: &clear_unaccepted_crm_alert/1,
           precondition: fn repo, locked -> eligible?(repo, locked, order.status, now) end
         ) do
      {:ok, %{status: :cancelled}} -> %{counts | cancelled: counts.cancelled + 1}
      _ -> counts
    end
  end

  defp cancellation(:created), do: {%{cancel_reason: :not_confirmed}, @unaccepted_reason}

  defp cancellation(_status),
    do: {%{cancel_reason: :other, cancel_note: @not_ready_reason}, @not_ready_reason}

  defp eligible?(repo, %Order{status: status, deleted_at: nil} = order, status, now)
       when status in @not_ready do
    info = repo.one(from(i in BranchInfo, where: i.branch_id == ^order.branch_id))
    deadline = closing_deadline(info, order)

    cond do
      not is_nil(order.crm) and not unanswered_frontpad?(order) -> {:error, :crm_managed}
      order.awaiting_payment -> {:error, :payment_in_progress}
      not expired?(deadline, now) -> {:error, :not_expired}
      payment_in_progress?(repo, order.id) -> {:error, :payment_in_progress}
      true -> {:ok, :ready}
    end
  end

  defp eligible?(_repo, _order, _status, _now), do: {:error, :order_changed}

  # A successful send is acceptance, even for legacy rows whose local status
  # was not advanced. In-flight requests must settle before cancellation.
  defp unanswered_frontpad?(%Order{crm: %{provider: "frontpad", status: status} = crm}) do
    status in ["pending", "failed", "unknown"] and
      Enum.all?(
        [
          crm.external_id,
          crm.external_number,
          crm.ref,
          crm.sent_at,
          crm.remote_status,
          crm.remote_status_code,
          crm.remote_status_at
        ],
        &is_nil/1
      )
  end

  defp unanswered_frontpad?(_order), do: false

  defp clear_unaccepted_crm_alert(changeset) do
    if unanswered_frontpad?(changeset.data),
      do: Order.crm_changeset(changeset, %{alert: nil}),
      else: changeset
  end

  defp payment_in_progress?(repo, order_id) do
    Payment
    |> where(
      [p],
      p.order_id == ^order_id and
        (p.status in [:authorized, :paid] or
           (p.status == :pending and p.method in [:online, :card, :sbp]))
    )
    |> lock("FOR UPDATE")
    |> repo.all()
    |> Enum.any?()
  end

  # A branch without a definite closing time needs an operator decision. A
  # 24-hour schedule also has no unambiguous end of day, so leave it open.
  def closing_deadline(nil, _order), do: nil

  def closing_deadline(%BranchInfo{} = info, order) do
    zone = LocalTime.timezone(info)

    date =
      case order.cook_by do
        %DateTime{} = at -> LocalTime.business_date(at, zone)
        nil -> order.business_date || LocalTime.business_date(order.inserted_at, zone)
      end

    schedule =
      Map.get(info.special_hours || %{}, Date.to_iso8601(date)) ||
        Map.get(info.working_hours || %{}, Enum.at(@weekdays, Date.day_of_week(date) - 1))

    closing_time(date, schedule, zone)
  end

  defp expired?(nil, _now), do: false
  defp expired?(deadline, now), do: DateTime.compare(now, deadline) == :gt

  defp closing_time(_date, %{"enabled" => enabled}, _zone)
       when enabled not in [true, "true"], do: nil

  defp closing_time(date, %{"open" => opening, "close" => closing}, zone) do
    with {:ok, open} <- Time.from_iso8601(with_seconds(opening)),
         {:ok, close} <- Time.from_iso8601(with_seconds(closing)),
         false <- Time.compare(open, close) == :eq do
      date = if Time.compare(close, open) == :lt, do: Date.add(date, 1), else: date
      LocalTime.naive_to_utc(NaiveDateTime.new!(date, close), zone)
    else
      _ -> nil
    end
  end

  defp closing_time(_date, _schedule, _zone), do: nil
  defp with_seconds(<<clock::binary-size(5)>>), do: clock <> ":00"
  defp with_seconds(clock), do: clock
end
