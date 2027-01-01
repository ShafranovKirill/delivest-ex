defmodule Delivest.Analytics do
  import Ecto.Query

  alias Delivest.LocalTime
  alias Delivest.Analytics.BranchComparison
  alias Delivest.Oms.{Order, OrderItem}
  alias Delivest.Oms
  alias Delivest.Repo

  @type branch_scope :: binary() | [binary()]
  @type period :: {Date.t(), Date.t()}

  @presets ~w(today yesterday week month this_month custom)
  @max_period_days 366
  @min_date ~D[0001-01-01]
  @max_date ~D[9999-12-31]

  def presets, do: @presets

  defdelegate checkout_receipts_cutoff(), to: Delivest.Analytics.OrderReceipts, as: :cutoff

  defdelegate capture_checkout_receipts(order, opts, as_of_at),
    to: Delivest.Analytics.OrderReceipts,
    as: :capture

  @doc "Ranks authorized branch report buckets for the staff comparison view."
  def branch_comparison_rows(rows, period, metric),
    do: BranchComparison.rows(rows, period, metric)

  @spec resolve_period(String.t() | nil, String.t() | nil, String.t() | nil, binary() | nil) ::
          period()
  def resolve_period(preset, from \\ nil, to \\ nil, branch_id \\ nil) do
    today = LocalTime.today(LocalTime.timezone(branch_id))

    case preset do
      "today" ->
        {today, today}

      "yesterday" ->
        {Date.add(today, -1), Date.add(today, -1)}

      "month" ->
        {Date.add(today, -29), today}

      "this_month" ->
        {Date.beginning_of_month(today), today}

      "custom" ->
        case validate_custom_period(from, to) do
          {:ok, period} -> period
          {:error, :invalid_period} -> {Date.add(today, -6), today}
        end

      _week_or_unknown ->
        {Date.add(today, -6), today}
    end
  end

  @spec validate_custom_period(term(), term()) :: {:ok, period()} | {:error, :invalid_period}
  def validate_custom_period(from, to) do
    with {:ok, from} <- parse_date(from),
         {:ok, to} <- parse_date(to) do
      {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
      days = Date.diff(to, from) + 1

      if days <= @max_period_days and
           Date.compare(from, @min_date) != :lt and
           Date.compare(to, @max_date) != :gt and
           Date.diff(from, @min_date) >= days do
        {:ok, {from, to}}
      else
        {:error, :invalid_period}
      end
    else
      _ -> {:error, :invalid_period}
    end
  end

  @spec previous_period(period()) :: period()
  def previous_period({from, to}) do
    days = Date.diff(to, from) + 1
    {Date.add(from, -days), Date.add(from, -1)}
  end

  # Closed local days are reused; an incomplete cache always falls back to the
  # original whole-period SQL, never to a partially populated report.
  def summary(scope, period) do
    cache_read(scope, period, :summary, [], fn ->
      raw_summary(scope, period)
    end)
  end

  def crm_split(scope, period) do
    cache_read(scope, period, :crm_split, [], fn ->
      raw_crm_split(scope, period)
    end)
  end

  def daily(scope, period) do
    cache_read(scope, period, :daily, [], fn ->
      raw_daily(scope, period)
    end)
  end

  def hourly(scope, period) do
    cache_read(scope, period, :hourly, [], fn ->
      raw_hourly(scope, period)
    end)
  end

  def categories(scope, period) do
    cache_read(scope, period, :categories, [], fn ->
      raw_categories(scope, period)
    end)
  end

  def status_counts(scope, period) do
    cache_read(scope, period, :status_counts, [], fn ->
      raw_status_counts(scope, period)
    end)
  end

  def top_products(scope, period, opts \\ []) do
    cache_read(scope, period, :top_products, opts, fn ->
      raw_top_products(scope, period, opts)
    end)
  end

  def breakdown(scope, period, field) when field in [:fulfillment_type, :payment_method] do
    cache_read(scope, period, field, [], fn ->
      raw_breakdown(scope, period, field)
    end)
  end

  defp cache_read(scope, _period, _kind, _opts, fetch) when is_list(scope), do: fetch.()

  defp cache_read(scope, period, kind, opts, fetch),
    do: Delivest.Analytics.SalesCache.read(scope, period, kind, opts, fetch)

  @doc false
  def sales_day_payload(branch_id, day) do
    period = {day, day}

    confirmation =
      branch_id
      |> sales_orders(period)
      |> where(
        [o],
        fragment("?->>'status'", o.crm) == "sent" and not is_nil(fragment("?->>'sent_at'", o.crm))
      )
      |> select([o], %{
        count: count(o.id),
        sum:
          coalesce(
            sum(
              fragment(
                "extract(epoch from ((?->>'sent_at')::timestamptz - ?))",
                o.crm,
                o.inserted_at
              )
            ),
            0
          )
      })
      |> Repo.one()

    category_products =
      branch_id
      |> items_query(period)
      |> group_by([_o, i], i.category_id)
      |> select(
        [_o, i],
        {i.category_id,
         type(fragment("array_agg(DISTINCT ?)", i.product_id), {:array, :binary_id})}
      )
      |> Repo.all()
      |> Map.new()

    %{
      summary: raw_summary(branch_id, period),
      crm_split: raw_crm_split(branch_id, period),
      confirmation: %{
        count: confirmation.count,
        sum: Decimal.to_string(Decimal.new(confirmation.sum))
      },
      hourly: raw_hourly(branch_id, period),
      top_products: raw_top_products(branch_id, period, limit: :all),
      categories:
        Enum.map(
          raw_categories(branch_id, period),
          &Map.put(&1, :product_ids, Map.get(category_products, &1.category_id, []))
        ),
      fulfillment_type: raw_breakdown(branch_id, period, :fulfillment_type),
      payment_method: raw_breakdown(branch_id, period, :payment_method),
      status_counts: raw_status_counts(branch_id, period)
    }
  end

  @spec summary(branch_scope(), period()) :: map()
  def raw_summary(branch_id, period) do
    totals = branch_id |> period_orders(period) |> select(^period_totals()) |> Repo.one()

    items_sold =
      branch_id
      |> items_query(period)
      |> select([_o, i], coalesce(sum(i.quantity), 0))
      |> Repo.one()

    %{revenue: revenue, orders_count: orders_count} = totals
    revenue = to_int(revenue)

    %{
      revenue: revenue,
      orders_count: orders_count,
      avg_check: if(orders_count > 0, do: round(revenue / orders_count), else: 0),
      items_sold: to_int(items_sold),
      cancelled_count: totals.cancelled_count,
      lost_count: totals.lost_count
    }
  end

  @doc "Summary for a local day through the same branch-local wall-clock time."
  def dashboard_summary_to(branch_id, %Date{} = date, %Time{} = local_time) do
    zone = LocalTime.timezone(branch_id)

    totals =
      branch_id
      |> period_orders({date, date})
      |> where(
        [o],
        fragment(
          "timezone(?, timezone('UTC', ?))::time <= ?::time",
          ^zone,
          o.inserted_at,
          ^local_time
        )
      )
      |> select(^period_totals())
      |> Repo.one()

    revenue = to_int(totals.revenue)
    orders_count = totals.orders_count

    %{
      revenue: revenue,
      orders_count: orders_count,
      avg_check: if(orders_count > 0, do: round(revenue / orders_count), else: 0),
      items_sold: 0,
      cancelled_count: totals.cancelled_count,
      lost_count: totals.lost_count
    }
  end

  @spec crm_split(branch_scope(), period()) :: map()
  def raw_crm_split(branch_id, period) do
    result = branch_id |> sales_orders(period) |> select(^crm_totals()) |> Repo.one()

    %{
      crm_orders: result.crm_orders,
      crm_revenue: to_int(result.crm_revenue),
      avg_confirm_seconds: result.avg_confirm_seconds && to_int(result.avg_confirm_seconds)
    }
  end

  @spec daily(branch_scope(), period()) :: [
          %{date: Date.t(), revenue: integer(), orders: integer()}
        ]
  def raw_daily(branch_ids, {from, to} = period) when is_list(branch_ids) do
    days = Date.diff(to, from) + 1

    if days < 1 or days > @max_period_days do
      raise ArgumentError, "daily period must contain 1 to #{@max_period_days} days"
    end

    raw_daily_query(Enum.uniq(branch_ids), period, LocalTime.timezone())
  end

  def raw_daily(branch_id, {from, to} = period) do
    days = Date.diff(to, from) + 1

    if days < 1 or days > @max_period_days do
      raise ArgumentError, "daily period must contain 1 to #{@max_period_days} days"
    end

    raw_daily_query(branch_id, period, LocalTime.timezone(branch_id))
  end

  defp raw_daily_query(scope, {from, to} = period, tz) do
    rows =
      scope
      |> sales_orders(period)
      |> group_by([o], selected_as(:day))
      |> select([o], %{
        day:
          selected_as(
            fragment("(timezone(?, timezone('UTC', ?)))::date", ^tz, o.inserted_at),
            :day
          ),
        revenue: coalesce(sum(o.total_amount), 0),
        orders: count(o.id)
      })
      |> Repo.all()
      |> Map.new(&{&1.day, &1})

    for date <- Date.range(from, to) do
      row = Map.get(rows, date, %{revenue: 0, orders: 0})
      %{date: date, revenue: to_int(row.revenue), orders: row.orders}
    end
  end

  @spec hourly(branch_scope(), period()) :: [
          %{hour: 0..23, revenue: integer(), orders: integer()}
        ]
  def raw_hourly(branch_ids, period) when is_list(branch_ids) do
    raw_hourly_query(Enum.uniq(branch_ids), period, LocalTime.timezone())
  end

  def raw_hourly(branch_id, period) do
    raw_hourly_query(branch_id, period, LocalTime.timezone(branch_id))
  end

  defp raw_hourly_query(scope, period, tz) do
    rows =
      scope
      |> sales_orders(period)
      |> group_by([o], selected_as(:hour))
      |> select([o], %{
        hour:
          selected_as(
            fragment(
              "extract(hour from timezone(?, timezone('UTC', ?)))::int",
              ^tz,
              o.inserted_at
            ),
            :hour
          ),
        revenue: coalesce(sum(o.total_amount), 0),
        orders: count(o.id)
      })
      |> Repo.all()
      |> Map.new(&{&1.hour, &1})

    for hour <- 0..23 do
      row = Map.get(rows, hour, %{revenue: 0, orders: 0})
      %{hour: hour, revenue: to_int(row.revenue), orders: row.orders}
    end
  end

  @spec top_products(branch_scope(), period(), keyword()) :: [map()]
  def raw_top_products(branch_id, period, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)

    branch_id
    |> items_query(period)
    |> group_by([_o, i], i.product_id)
    |> select([o, i], %{
      product_id: i.product_id,
      title: max(i.title),
      category_name: max(i.category_name),
      quantity: sum(i.quantity),
      revenue: sum(i.price * i.quantity),
      orders: count(o.id, :distinct)
    })
    |> sort_products(Keyword.get(opts, :sort_by, :revenue))
    |> maybe_limit(limit)
    |> Repo.all()
    |> Enum.map(&normalize_amounts/1)
    |> with_share(:revenue)
  end

  defp maybe_limit(query, :all), do: query
  defp maybe_limit(query, limit), do: limit(query, ^limit)

  @spec categories(branch_scope(), period()) :: [map()]
  def raw_categories(branch_id, period) do
    branch_id
    |> items_query(period)
    |> group_by([_o, i], i.category_id)
    |> select([o, i], %{
      category_id: i.category_id,
      category_name: max(i.category_name),
      quantity: sum(i.quantity),
      revenue: selected_as(sum(i.price * i.quantity), :revenue),
      orders: count(o.id, :distinct),
      products: count(i.product_id, :distinct)
    })
    |> order_by(desc: selected_as(:revenue))
    |> Repo.all()
    |> Enum.map(&normalize_amounts/1)
    |> with_share(:revenue)
  end

  @spec breakdown(branch_scope(), period(), :fulfillment_type | :payment_method) :: [map()]
  def raw_breakdown(branch_id, period, field)
      when field in [:fulfillment_type, :payment_method] do
    branch_id
    |> sales_orders(period)
    |> group_by([o], field(o, ^field))
    |> select([o], %{
      key: field(o, ^field),
      orders: count(o.id),
      revenue: coalesce(sum(o.total_amount), 0)
    })
    |> order_by([o], desc: count(o.id))
    |> Repo.all()
    |> Enum.map(&normalize_amounts/1)
    |> with_share(:orders)
  end

  @spec status_counts(branch_scope(), period()) :: %{atom() => non_neg_integer()}
  def raw_status_counts(branch_id, period) do
    branch_id
    |> period_orders(period)
    |> group_by([o], o.status)
    |> select([o], {o.status, count(o.id)})
    |> Repo.all()
    |> Map.new()
  end

  @spec client_summary(binary(), [binary()] | :all, keyword()) :: map()
  def client_summary(client_id, branch_ids, opts \\ []) do
    base =
      Order
      |> where([o], o.client_id == ^client_id and is_nil(o.deleted_at))
      |> Oms.sold_orders()
      |> scope_branches(branch_ids)

    totals_query =
      if Keyword.get(opts, :finance?, true) do
        select(base, [o], %{
          orders_count: count(o.id),
          spent: coalesce(sum(o.total_amount), 0),
          first_order_at: min(o.inserted_at),
          last_order_at: max(o.inserted_at)
        })
      else
        select(base, [o], %{
          orders_count: count(o.id),
          first_order_at: min(o.inserted_at),
          last_order_at: max(o.inserted_at)
        })
      end

    totals = Repo.one(totals_query)

    favourites =
      base
      |> join(:inner, [o], i in OrderItem, on: i.order_id == o.id)
      |> group_by([_o, i], i.product_id)
      |> select([_o, i], %{title: max(i.title), quantity: selected_as(sum(i.quantity), :qty)})
      |> order_by(desc: selected_as(:qty))
      |> limit(5)
      |> Repo.all()
      |> Enum.map(&%{&1 | quantity: to_int(&1.quantity)})

    spent = if Map.has_key?(totals, :spent), do: to_int(totals.spent)

    totals
    |> Map.put(:spent, spent)
    |> Map.put(
      :avg_check,
      if(is_integer(spent) and totals.orders_count > 0,
        do: round(spent / totals.orders_count),
        else: spent
      )
    )
    |> Map.put(:favourites, favourites)
  end

  # A list is a network scope: one franchise calendar and one bounded SQL
  # predicate. Branch scopes retain their own local calendar.
  defp period_orders(branch_ids, {from, to}) when is_list(branch_ids) do
    zone = LocalTime.timezone()
    starts_at = LocalTime.start_of_day_utc(from, zone)
    ends_at = LocalTime.start_of_day_utc(Date.add(to, 1), zone)

    from(o in Order,
      where: is_nil(o.deleted_at) and o.branch_id in ^Enum.uniq(branch_ids),
      where: o.inserted_at >= ^starts_at and o.inserted_at < ^ends_at
    )
  end

  defp period_orders(branch_id, {from, to}) do
    from(o in Order,
      where: o.branch_id == ^branch_id and is_nil(o.deleted_at),
      where: o.inserted_at >= ^LocalTime.start_of_day_utc(from, LocalTime.timezone(branch_id)),
      where: o.inserted_at <= ^LocalTime.end_of_day_utc(to, LocalTime.timezone(branch_id))
    )
  end

  defp sales_orders(branch_id, period) do
    branch_id
    |> period_orders(period)
    |> Oms.sold_orders()
  end

  defp crm_totals do
    crm = dynamic([o], not is_nil(o.crm))

    confirmed =
      dynamic(
        [o],
        fragment("?->>'status'", o.crm) == "sent" and not is_nil(fragment("?->>'sent_at'", o.crm))
      )

    %{
      crm_orders: dynamic([o], filter(count(o.id), ^crm)),
      crm_revenue: dynamic([o], coalesce(filter(sum(o.total_amount), ^crm), 0)),
      avg_confirm_seconds:
        dynamic(
          [o],
          filter(
            avg(
              fragment(
                "extract(epoch from ((?->>'sent_at')::timestamptz - ?))",
                o.crm,
                o.inserted_at
              )
            ),
            ^confirmed
          )
        )
    }
  end

  defp period_totals do
    sold = Oms.sold_filter()

    %{
      revenue: dynamic([o], coalesce(filter(sum(o.total_amount), ^sold), 0)),
      orders_count: dynamic([o], filter(count(o.id), ^sold)),
      cancelled_count: dynamic([o], filter(count(o.id), ^Oms.cancelled_filter())),
      lost_count: dynamic([o], filter(count(o.id), ^Oms.lost_filter()))
    }
  end

  defp items_query(branch_id, period) do
    branch_id
    |> sales_orders(period)
    |> join(:inner, [o], i in OrderItem, on: i.order_id == o.id)
  end

  defp scope_branches(query, :all), do: query
  defp scope_branches(query, branch_ids), do: where(query, [o], o.branch_id in ^branch_ids)

  defp sort_products(query, :quantity),
    do: order_by(query, [_o, i], desc: sum(i.quantity), desc: sum(i.price * i.quantity))

  defp sort_products(query, _revenue),
    do: order_by(query, [_o, i], desc: sum(i.price * i.quantity), desc: sum(i.quantity))

  defp normalize_amounts(row) do
    row
    |> Map.update(:revenue, 0, &to_int/1)
    |> Map.update(:quantity, 0, &to_int/1)
  end

  defp with_share(rows, key) do
    total = rows |> Enum.map(&Map.fetch!(&1, key)) |> Enum.sum()

    Enum.map(rows, fn row ->
      share = if total > 0, do: Float.round(Map.fetch!(row, key) * 100 / total, 1), else: 0.0
      Map.put(row, :share, share)
    end)
  end

  defp to_int(nil), do: 0
  defp to_int(%Decimal{} = value), do: Decimal.to_integer(Decimal.round(value))
  defp to_int(value) when is_integer(value), do: value
  defp to_int(value) when is_float(value), do: round(value)

  defp parse_date(value) when is_binary(value), do: Date.from_iso8601(value)
  defp parse_date(_), do: :error
end

defmodule Delivest.Attribution do
  @moduledoc "Local order attribution and registered advertising hooks."

  defdelegate cutoff(), to: Delivest.Attribution.Receipts
  defdelegate capture(order, opts, as_of_at), to: Delivest.Attribution.Receipts

  def capture_order(order, opts, as_of_at),
    do: provider().capture_order(order, opts, as_of_at)

  def record_transition(order, from, to),
    do: provider().record_transition(order, from, to)

  defp provider, do: Application.fetch_env!(:delivest, :attribution_provider)
end
