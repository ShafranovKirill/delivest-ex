defmodule DelivestWeb.Staff.StatisticsLive.FilterState do
  @moduledoc "URL filter, comparison period and chart selection transformations."
  use DelivestWeb, :html

  alias Delivest.Analytics
  alias Delivest.Analytics.OrderHeatmap

  def comparison_mode(mode) when mode in ["true", "previous"], do: "previous"
  def comparison_mode(mode) when mode in ["year", "custom"], do: mode
  def comparison_mode(_), do: nil

  def resolve_comparison(nil, _, _), do: {nil, nil}

  def resolve_comparison(mode, {from, to} = period, params) do
    dates =
      case mode do
        "previous" -> Analytics.previous_period(period)
        "year" -> {Date.shift(from, year: -1), Date.shift(to, year: -1)}
        "custom" -> {params["compare_from"], params["compare_to"]}
      end

    {from, to} = dates
    from = if is_struct(from, Date), do: Date.to_iso8601(from), else: from
    to = if is_struct(to, Date), do: Date.to_iso8601(to), else: to

    case Analytics.validate_custom_period(from, to) do
      {:ok, value} -> {value, nil}
      _ -> {nil, gettext("Choose a valid comparison period of up to 366 days")}
    end
  end

  def maybe_put_custom(query, %{"period" => "custom"} = params, {from, to}) do
    query
    |> Map.put("from", params |> Map.get("from", Date.to_iso8601(from)) |> safe_date_param())
    |> Map.put("to", params |> Map.get("to", Date.to_iso8601(to)) |> safe_date_param())
  end

  def maybe_put_custom(query, _params, _period), do: query

  def compact_query(query),
    do:
      Map.reject(query, fn {key, value} ->
        value in [nil, ""] or (key == "compare" and value == "false")
      end)

  def safe_date_param(value) when is_binary(value) do
    if Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, value), do: value, else: ""
  end

  def safe_date_param(_value), do: ""

  def sanitize_branch_filter(params) do
    case Map.fetch(params, "branch_id") do
      :error -> params
      {:ok, value} when is_binary(value) -> params
      _ -> Map.put(params, "branch_id", "invalid-branch")
    end
  end

  def report_filters(params),
    do: Map.take(params, ["channel", "link_id", "link_search", "branch_ids", "branch_id", "page"])

  def scalar_query(params),
    do: params |> Enum.filter(fn {_key, value} -> is_binary(value) end) |> Map.new()

  def available_granularities({from, to}) do
    case Date.diff(to, from) + 1 do
      days when days <= 7 -> ~w(day)
      days when days <= 31 -> ~w(day week)
      _ -> ~w(day week month)
    end
  end

  def valid_granularity(value, period),
    do: if(value in available_granularities(period), do: value, else: nil)

  def granularity(value, {from, to} = period) do
    valid_granularity(value, period) ||
      case Date.diff(to, from) + 1 do
        days when days <= 31 -> "day"
        days when days <= 90 -> "week"
        _ -> "month"
      end
  end

  def period_query(assigns) do
    {from, to} = assigns.period

    %{
      "period" => assigns.preset,
      "compare" => assigns.comparison_mode,
      "compare_from" => assigns.comparison_from,
      "compare_to" => assigns.comparison_to
    }
    |> then(fn query ->
      if assigns.preset == "custom",
        do: Map.merge(query, %{"from" => Date.to_iso8601(from), "to" => Date.to_iso8601(to)}),
        else: query
    end)
    |> compact_query()
  end

  def statistics_scope(assigns),
    do: if(assigns.current_branch, do: {:branch, assigns.current_branch.id}, else: :network)

  def heatmap_query_value(assigns, key) do
    {from, to} = OrderHeatmap.default_period(statistics_scope(assigns))
    defaults = %{heatmap_from: Date.to_iso8601(from), heatmap_to: Date.to_iso8601(to)}

    if assigns.heatmap_from == defaults.heatmap_from and
         assigns.heatmap_to == defaults.heatmap_to,
       do: nil,
       else: Map.fetch!(assigns, key)
  end

  def tab_path(assigns, tab, overrides \\ %{}) do
    {from, to} = assigns.period

    query =
      %{
        "tab" => tab,
        "period" => assigns.preset,
        "sort" => to_string(assigns.sort),
        "granularity" => assigns.granularity_override,
        "compare" => assigns.comparison_mode,
        "compare_from" => assigns.comparison_from,
        "compare_to" => assigns.comparison_to,
        "channel" => assigns.report_filters["channel"],
        "branch_id" => assigns.report_filters["branch_id"],
        "branch_ids" => assigns.report_filters["branch_ids"],
        "link_id" => assigns.report_filters["link_id"],
        "link_search" => assigns.report_filters["link_search"],
        "heatmap_from" => heatmap_query_value(assigns, :heatmap_from),
        "heatmap_to" => heatmap_query_value(assigns, :heatmap_to),
        "fulfillment" =>
          if(assigns[:heatmap_fulfillment] != "all", do: assigns[:heatmap_fulfillment]),
        "heatmap_branch" => assigns[:heatmap_branch_id],
        "metric" => if(assigns[:comparison_metric] != "revenue", do: assigns[:comparison_metric])
      }
      |> compact_query()
      |> then(fn q ->
        if assigns.preset == "custom",
          do:
            Map.merge(q, %{
              "from" => assigns.custom_from || Date.to_iso8601(from),
              "to" => assigns.custom_to || Date.to_iso8601(to)
            }),
          else: q
      end)
      |> Map.merge(overrides)

    query =
      if assigns.current_branch,
        do: query,
        else: Map.drop(query, ~w(tab branch_id branch_ids heatmap_branch))

    statistics_path(assigns, compact_query(query), tab)
  end

  def statistics_path(assigns, query, tab \\ nil) do
    query =
      if assigns.current_branch,
        do: query,
        else: Map.drop(query, ~w(tab branch_id branch_ids heatmap_branch))

    prefix =
      if assigns.current_branch, do: "/staff/b/#{assigns.current_branch.slug}", else: "/staff"

    route =
      if assigns.current_branch do
        if assigns.section, do: "/analytics/#{assigns.section}", else: "/statistics"
      else
        case tab || assigns.tab do
          "sales" when assigns.live_action == :network_summary ->
            "/network"

          "overview" ->
            "/network"

          "franchise" ->
            "/network/comparison"

          "cancelled" ->
            "/network/cancellations"

          value
          when value in ~w(sales products categories orders channels sources funnel customers) ->
            "/network/#{value}"

          _ ->
            "/network"
        end
      end

    prefix <> route <> "?" <> Plug.Conn.Query.encode(query)
  end
end
