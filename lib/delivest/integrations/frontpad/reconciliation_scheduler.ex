defmodule Delivest.Integrations.Frontpad.ReconciliationScheduler do
  use Oban.Worker, queue: :crm, max_attempts: 3

  import Ecto.Query

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Availability
  alias Delivest.Integrations.Frontpad.ReconciliationWorker
  alias Delivest.Oms.{Order, OrderDeadline}
  alias Delivest.Oms.Workers.StaleOrderWorker
  alias Delivest.Repo

  @page_size 100
  @open_statuses [:created, :accepted, :preparing, :ready, :delivering]
  @closing_window_seconds 24 * 60 * 60

  @impl Oban.Worker
  def perform(_job), do: {:ok, schedule_due()}

  def schedule_due(now \\ DateTime.utc_now()) do
    infos =
      Repo.all(
        from i in BranchInfo,
          where: fragment("? #>> '{frontpad,status_reconciliation}' = 'true'", i.crm)
      )
      |> Enum.filter(&enabled?/1)

    if infos == [] do
      0
    else
      by_branch = Map.new(infos, &{&1.branch_id, {&1, delivery_minutes(&1)}})
      schedule_page(now, by_branch, nil, 0)
    end
  end

  @spec due?(Order.t(), BranchInfo.t(), String.t(), DateTime.t(), pos_integer()) :: boolean()
  def due?(order, info, mode, now, delivery_minutes)

  def due?(%Order{} = order, %BranchInfo{} = info, mode, %DateTime{} = now, delivery_minutes)
      when mode in ["overdue", "closing"] and is_integer(delivery_minutes) and
             delivery_minutes > 0 do
    enabled?(info) and eligible?(order, info, now, delivery_minutes) and
      stage_due?(order, info, mode, now, delivery_minutes)
  end

  def due?(_order, _info, _mode, _now, _delivery_minutes), do: false

  defp enabled?(%BranchInfo{crm: %{enabled: true, provider: :frontpad, frontpad: frontpad} = crm})
       when not is_nil(frontpad) do
    Map.get(frontpad, :status_reconciliation, false) == true and
      Availability.crm(crm, :frontpad).capabilities.orders
  end

  defp enabled?(_info), do: false

  defp eligible?(order, info, now, delivery_minutes) do
    crm = order.crm

    order.branch_id == info.branch_id and order.status in @open_statuses and
      is_nil(order.deleted_at) and is_map(crm) and crm.provider == "frontpad" and
      crm.status == "sent" and is_binary(crm.external_id) and crm.external_id != "" and
      DateTime.diff(now, order.cook_by || order.inserted_at, :second) <= 72 * 60 * 60 and
      DateTime.compare(OrderDeadline.at(order, delivery_minutes), now) != :gt
  end

  defp stage_due?(order, info, "closing", now, _delivery_minutes) do
    close = StaleOrderWorker.closing_deadline(info, order)

    is_nil(Map.get(order.crm, :frontpad_closing_checked_at)) and not is_nil(close) and
      DateTime.compare(now, close) != :lt and
      DateTime.diff(now, close, :second) <= @closing_window_seconds
  end

  defp stage_due?(order, info, "overdue", now, delivery_minutes) do
    close = StaleOrderWorker.closing_deadline(info, order)

    is_nil(Map.get(order.crm, :frontpad_overdue_checked_at)) and
      is_nil(Map.get(order.crm, :frontpad_closing_checked_at)) and
      (is_nil(close) or DateTime.compare(now, close) == :lt) and
      DateTime.compare(now, DateTime.add(OrderDeadline.at(order, delivery_minutes), 30, :minute)) !=
        :lt
  end

  defp schedule_page(now, by_branch, cursor, count) do
    branch_ids = Map.keys(by_branch)

    query =
      from o in Order,
        where:
          o.branch_id in ^branch_ids and o.status in ^@open_statuses and
            is_nil(o.deleted_at) and o.inserted_at <= ^now and
            fragment("?->>'provider' = 'frontpad'", o.crm) and
            fragment("?->>'status' = 'sent'", o.crm) and
            fragment("nullif(?->>'external_id', '') IS NOT NULL", o.crm) and
            fragment("?->>'frontpad_closing_checked_at' IS NULL", o.crm) and
            fragment("coalesce(?, ?) >= ? - interval '72 hours'", o.cook_by, o.inserted_at, ^now),
        order_by: [asc: o.id],
        limit: @page_size

    orders =
      if(cursor, do: where(query, [o], o.id > ^cursor), else: query)
      |> Repo.all()

    count =
      Enum.reduce(orders, count, fn order, count ->
        {info, minutes} = Map.fetch!(by_branch, order.branch_id)

        mode =
          if eligible?(order, info, now, minutes) do
            cond do
              stage_due?(order, info, "closing", now, minutes) -> "closing"
              stage_due?(order, info, "overdue", now, minutes) -> "overdue"
              true -> nil
            end
          end

        if mode do
          job =
            %{order_id: order.id, mode: mode}
            |> ReconciliationWorker.new()
            |> Oban.insert!()

          if job.conflict?, do: count, else: count + 1
        else
          count
        end
      end)

    if length(orders) == @page_size,
      do: schedule_page(now, by_branch, List.last(orders).id, count),
      else: count
  end

  defp delivery_minutes(%BranchInfo{branch_id: id, delivery_time: minutes}) do
    # Keep the same fallback and branch-specific padding as OrderDeadline.
    if is_integer(minutes) and minutes > 0,
      do: minutes + Delivest.Intake.extra_minutes(id),
      else: 60 + Delivest.Intake.extra_minutes(id)
  end
end
