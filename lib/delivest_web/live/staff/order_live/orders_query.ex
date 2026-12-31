defmodule DelivestWeb.Staff.OrderLive.OrdersQuery do
  alias Delivest.LocalTime
  alias DelivestWeb.Staff.PaginationPolicy

  @keys [
    "search",
    "period",
    "status",
    "receiving",
    "payment",
    "source",
    "problem",
    "hour",
    "sold",
    "sort",
    "date_from",
    "date_to",
    "page",
    "page_size",
    "cursor"
  ]

  def parse(params, branch_id) do
    selected = %{
      search: scalar(params, "search", ""),
      period: scalar(params, "period", "today"),
      status: scalar(params, "status", ""),
      receiving: scalar(params, "receiving", ""),
      payment: scalar(params, "payment", ""),
      source: scalar(params, "source", ""),
      problem: Map.get(params, "problem", "") == "true",
      hour: hour_param(params["hour"]),
      sold: params["sold"] == "true",
      sort: if(params["period"] == "active", do: "time", else: scalar(params, "sort", "urgency")),
      date_from: scalar(params, "date_from", ""),
      date_to: scalar(params, "date_to", "")
    }

    today = LocalTime.today(LocalTime.timezone(branch_id))

    {date_from, date_to} =
      date_range(selected.period, selected.date_from, selected.date_to, today)

    %{
      selected: selected,
      filters: %{
        branch_id: branch_id,
        search: selected.search,
        status: selected.status,
        active: selected.period == "active",
        receiving: selected.receiving,
        payment: selected.payment,
        source: selected.source,
        problem: selected.problem,
        hour: selected.hour,
        sold: selected.sold,
        sort: selected.sort,
        date_from: date_from,
        date_to: date_to
      },
      page: %{
        page: page_param(params["page"], 1),
        page_size: PaginationPolicy.size(params["page_size"]),
        cursor: scalar(params, "cursor", "")
      },
      query: canonical_query(params)
    }
  end

  def canonical_query(params) do
    query = clean(params)

    query =
      if Map.has_key?(query, "page_size"),
        do: Map.put(query, "page_size", PaginationPolicy.size(query["page_size"])),
        else: query

    if Map.has_key?(query, "page"),
      do: Map.put(query, "page", page_param(query["page"], 1)),
      else: query
  end

  def clean(params) do
    params
    |> Map.take(@keys)
    |> Map.reject(fn {key, value} ->
      (not is_binary(value) and not (key in ["page", "page_size"] and is_integer(value))) or
        value in [nil, ""] or (key == "problem" and value == "false") or
        (key == "sold" and value != "true") or
        (key == "hour" and is_nil(hour_param(value)))
    end)
  end

  defp scalar(params, key, fallback) do
    case params[key] do
      value when is_binary(value) -> value
      _ -> fallback
    end
  end

  defp hour_param(value) when is_binary(value) do
    case Integer.parse(value) do
      {hour, ""} when hour in 0..23 -> hour
      _ -> nil
    end
  end

  defp hour_param(_), do: nil

  defp page_param(value, _fallback) when is_integer(value) and value > 0, do: value

  defp page_param(value, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> number
      _ -> fallback
    end
  end

  defp page_param(_value, fallback), do: fallback

  defp date_range("today", _from, _to, today), do: {today, today}
  defp date_range("active", _from, _to, _today), do: {nil, nil}
  defp date_range("tomorrow", _from, _to, today), do: day(today, 1)
  defp date_range("yesterday", _from, _to, today), do: day(today, -1)
  defp date_range("week", _from, _to, today), do: {Date.add(today, -7), nil}
  defp date_range("month", _from, _to, today), do: {Date.add(today, -30), nil}
  defp date_range("custom", from, to, _today), do: {parse_date(from), parse_date(to)}
  defp date_range(_period, _from, _to, _today), do: {nil, nil}

  defp day(today, offset) do
    date = Date.add(today, offset)
    {date, date}
  end

  defp parse_date(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _error -> nil
    end
  end
end
