defmodule Delivest.Analytics.NetworkOperations do
  @moduledoc "Read-only network operations reports; monetary amounts are kopecks."
  import Ecto.Query

  alias Delivest.{
    Analytics.DeliveryQuality,
    Analytics.Overview,
    Features,
    Gateway,
    Identity,
    LocalTime,
    Repo
  }

  alias Delivest.Fiscal.Receipt
  alias Delivest.Loyalty.{Account, Entry}
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Payment, Refund}

  @reports ~w(money payments refunds receipts delivery promotions loyalty)
  def reports, do: @reports

  def read(staff, report, period, params \\ %{})

  def read(staff, report, period, params) when report in @reports do
    with :ok <- Overview.valid_period(period),
         true <- Identity.can_view_franchise?(staff) || {:error, :forbidden} do
      branches = Identity.list_franchise_branches(preload: :info)
      ids = Enum.map(branches, & &1.id)
      zone = LocalTime.timezone()
      {from, until} = bounds(period, zone)
      coverage = module_coverage(report, ids)

      if report in ~w(promotions loyalty) and coverage.enabled_branches == 0 do
        {:error, :disabled}
      else
        result = load(report, staff, ids, period, from, until, params)

        crm_branches =
          if report == "loyalty", do: Enum.count(branches, &Gateway.crm?(&1, :loyalty)), else: 0

        state =
          if coverage.disabled_branches > 0 or crm_branches > 0,
            do: :partial,
            else: result.state

        {:ok,
         Map.merge(result, %{
           report: report,
           timezone: zone,
           period: period,
           state: state,
           module_coverage: coverage,
           external_loyalty_branches: crm_branches,
           loyalty_source: if(report == "loyalty", do: :internal_ledger, else: nil),
           historical_coverage: :unknown,
           collection_started_at: nil
         })}
      end
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def read(_, _, _, _), do: {:error, :invalid_report}

  defp module_coverage(report, ids) do
    key =
      case report do
        "promotions" -> "promotions"
        "loyalty" -> "loyalty"
        _ -> nil
      end

    enabled =
      if key,
        do: Features.enabled_branches_many([key], ids)[key],
        else: MapSet.new(ids)

    %{
      enabled_branches: MapSet.size(enabled),
      disabled_branches: length(ids) - MapSet.size(enabled)
    }
  end

  defp bounds({first, last}, zone) do
    {LocalTime.start_of_day_utc(first, zone),
     last |> Date.add(1) |> LocalTime.start_of_day_utc(zone)}
  end

  defp load("money", _staff, ids, _period, from, until, params) do
    payment_events =
      from(p in Payment,
        where: p.branch_id in ^ids and p.status == :paid,
        where: not is_nil(p.paid_at) and p.paid_at >= ^from and p.paid_at < ^until,
        select: %{branch_id: p.branch_id, method: p.method, paid: p.amount, refunded: 0}
      )

    refund_events =
      from(r in Refund,
        join: p in Payment,
        on: p.id == r.payment_id,
        where: p.branch_id in ^ids and r.status == :succeeded,
        where: not is_nil(r.refunded_at) and r.refunded_at >= ^from and r.refunded_at < ^until,
        select: %{branch_id: p.branch_id, method: p.method, paid: 0, refunded: r.amount}
      )

    grouped =
      from(e in subquery(union_all(payment_events, ^refund_events)),
        group_by: [e.branch_id, e.method],
        select: %{
          branch_id: e.branch_id,
          method: e.method,
          paid: sum(e.paid),
          refunded: sum(e.refunded)
        }
      )

    total = Repo.one(from(g in subquery(grouped), select: count()))
    {number, size, pages} = pagination(params, total)

    rows =
      grouped
      |> order_by([e], asc: e.branch_id, asc: e.method)
      |> limit(^size)
      |> offset(^(size * (number - 1)))
      |> Repo.all()
      |> Enum.map(&Map.put(&1, :difference, &1.paid - &1.refunded))

    paid = Repo.aggregate(payment_events, :sum, :amount) || 0
    refunded = Repo.aggregate(refund_events, :sum, :amount) || 0

    missing_payments =
      Repo.aggregate(
        from(p in Payment,
          where: p.branch_id in ^ids and p.status == :paid and is_nil(p.paid_at)
        ),
        :count
      )

    missing_refunds =
      Repo.aggregate(
        from(r in Refund,
          join: p in Payment,
          on: p.id == r.payment_id,
          where: p.branch_id in ^ids and r.status == :succeeded and is_nil(r.refunded_at)
        ),
        :count
      )

    %{
      summary: %{paid: paid, refunded: refunded, difference: paid - refunded},
      rows: rows,
      page: number,
      page_size: size,
      pages: pages,
      total: total,
      gaps: %{payments: missing_payments, refunds: missing_refunds},
      state:
        if(missing_payments + missing_refunds > 0,
          do: :partial,
          else: if(total == 0, do: :empty, else: :ready)
        )
    }
  end

  defp load("delivery", staff, _ids, period, _from, _until, _params) do
    {:ok, result} = DeliveryQuality.read(staff, :network, period)
    {:ok, branch_rows} = DeliveryQuality.branch_summary(staff, :network, period)

    %{
      summary: result.summary,
      rows: result.daily,
      branch_rows: branch_rows,
      state:
        if(result.summary.missing > 0,
          do: :partial,
          else: if(result.summary.total == 0, do: :empty, else: :ready)
        )
    }
  end

  defp load("payments", _staff, ids, _period, from, until, params) do
    query =
      from(p in Payment,
        join: o in Order,
        on: o.id == p.order_id,
        where: p.branch_id in ^ids,
        where: fragment("COALESCE(?,?)", p.paid_at, p.inserted_at) >= ^from,
        where: fragment("COALESCE(?,?)", p.paid_at, p.inserted_at) < ^until,
        select: %{
          id: p.id,
          branch_id: p.branch_id,
          order_number: o.number,
          method: p.method,
          amount: p.amount,
          status: p.status,
          occurred_at: p.paid_at,
          recorded_at: p.inserted_at
        }
      )

    page(query, params)
  end

  defp load("refunds", _staff, ids, _period, from, until, params) do
    query =
      from(r in Refund,
        join: p in Payment,
        on: p.id == r.payment_id,
        join: o in Order,
        on: o.id == r.order_id and o.id == p.order_id,
        where: p.branch_id in ^ids,
        where: fragment("COALESCE(?,?)", r.refunded_at, r.inserted_at) >= ^from,
        where: fragment("COALESCE(?,?)", r.refunded_at, r.inserted_at) < ^until,
        select: %{
          id: r.id,
          payment_id: r.payment_id,
          branch_id: p.branch_id,
          order_number: o.number,
          method: p.method,
          amount: r.amount,
          status: r.status,
          reason: r.reason,
          occurred_at: r.refunded_at,
          recorded_at: r.inserted_at
        }
      )

    page(query, params)
  end

  defp load("receipts", _staff, ids, _period, from, until, params) do
    query =
      from(r in Receipt,
        join: o in Order,
        on: o.id == r.order_id,
        where: r.branch_id in ^ids and r.inserted_at >= ^from and r.inserted_at < ^until,
        select: %{
          id: r.id,
          branch_id: r.branch_id,
          order_number: o.number,
          kind: r.kind,
          status: r.status,
          provider: r.provider,
          amount: r.amount,
          error: r.error,
          recorded_at: r.inserted_at
        }
      )

    page(query, params)
  end

  defp load("promotions", _staff, ids, _period, from, until, params) do
    grouped_sql = """
    WITH applied AS (
      SELECT o.id AS order_id,
        COALESCE(NULLIF(p.value->>'promotion_id',''),o.id::text || ':' || p.ordinality::text) AS promotion_id,
        COALESCE(p.value->>'name','—') AS name,
        COALESCE((p.value->>'discount')::bigint,0) AS discount
      FROM orders o
      CROSS JOIN LATERAL jsonb_array_elements(COALESCE(o.promotions,'[]'::jsonb))
        WITH ORDINALITY p(value,ordinality)
      WHERE o.branch_id=ANY($1::uuid[]) AND o.deleted_at IS NULL AND o.status='completed'
        AND o.inserted_at >= $2::timestamp AND o.inserted_at < $3::timestamp
    ), per_order AS (
      SELECT order_id,promotion_id,max(name) AS name,sum(discount)::bigint AS discount
      FROM applied GROUP BY order_id,promotion_id
    )
    SELECT promotion_id,max(name) AS name,count(*)::bigint AS uses,
      sum(discount)::bigint AS discount
    FROM per_order GROUP BY promotion_id
    """

    args = [Enum.map(ids, &Ecto.UUID.dump!/1), DateTime.to_naive(from), DateTime.to_naive(until)]
    [[total]] = Repo.query!("SELECT count(*)::bigint FROM (#{grouped_sql}) grouped", args).rows
    {number, size, pages} = pagination(params, total)

    grouped =
      Repo.query!(
        grouped_sql <> " ORDER BY discount DESC,promotion_id LIMIT $4 OFFSET $5",
        args ++ [size, size * (number - 1)]
      ).rows

    rows =
      Enum.map(grouped, fn [id, name, uses, discount] ->
        %{id: id, name: name, uses: uses, discount: discount}
      end)

    %{
      rows: rows,
      page: number,
      page_size: size,
      pages: pages,
      total: total,
      state: if(total == 0, do: :empty, else: :ready)
    }
  end

  defp load("loyalty", _staff, ids, _period, from, until, params) do
    query =
      from(e in Entry,
        where:
          (e.branch_id in ^ids or is_nil(e.branch_id)) and
            e.inserted_at >= ^from and e.inserted_at < ^until,
        select: %{
          id: e.id,
          branch_id: e.branch_id,
          order_id: e.order_id,
          kind: e.kind,
          amount: e.amount,
          recorded_at: e.inserted_at
        }
      )

    result = page(query, params)

    by_kind =
      from(e in Entry,
        where:
          (e.branch_id in ^ids or is_nil(e.branch_id)) and
            e.inserted_at >= ^from and e.inserted_at < ^until,
        group_by: e.kind,
        select: {e.kind, sum(e.amount)}
      )
      |> Repo.all()
      |> Map.new()

    balance = Repo.one(from(a in Account, select: sum(a.balance))) || 0
    Map.merge(result, %{by_kind: by_kind, balance: balance})
  end

  defp page(query, params) do
    total = Repo.aggregate(query, :count)
    {number, size, pages} = pagination(params, total)

    rows =
      query
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(^size)
      |> offset(^(size * (number - 1)))
      |> Repo.all()

    %{rows: rows, page: number, page_size: size, pages: pages, total: total, state: state(rows)}
  end

  defp pagination(params, total) do
    size =
      if params["page_size"] in ~w(20 50 100),
        do: String.to_integer(params["page_size"]),
        else: 20

    pages = max(1, ceil(total / size))

    number =
      case Integer.parse(to_string(params["page"] || "1")) do
        {value, ""} when value > 0 -> min(value, pages)
        _ -> 1
      end

    {number, size, pages}
  end

  defp state([]), do: :empty
  defp state(_), do: :ready
end
