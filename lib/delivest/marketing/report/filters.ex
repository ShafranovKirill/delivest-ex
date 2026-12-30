defmodule Delivest.Marketing.Report.Filters do
  @moduledoc false
  @max_days 90

  def normalize_filters(filters) do
    today = Date.utc_today()
    from_on = parse_date(Map.get(filters, :from, Map.get(filters, "from")), Date.add(today, -89))
    to_on = parse_date(Map.get(filters, :to, Map.get(filters, "to")), today)
    branch = Map.get(filters, :branch_id, Map.get(filters, "branch_id"))
    branch_key = if is_nil(branch) or branch == "", do: "all", else: branch

    valid_branch = branch_key == "all" or match?({:ok, _}, Ecto.UUID.cast(branch_key))

    if match?(%Date{}, from_on) and match?(%Date{}, to_on) and
         Date.compare(from_on, to_on) != :gt and Date.diff(to_on, from_on) < @max_days and
         Date.compare(to_on, today) != :gt and valid_branch,
       do: {:ok, from_on, to_on, branch_key},
       else: {:error, :invalid_report_filters}
  end

  defp parse_date(nil, default), do: default
  defp parse_date(%Date{} = date, _), do: date

  defp parse_date(value, _) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> :invalid
    end
  end

  defp parse_date(_, _), do: :invalid
end
