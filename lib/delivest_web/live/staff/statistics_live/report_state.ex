defmodule DelivestWeb.Staff.StatisticsLive.ReportState do
  @moduledoc "Pure decisions for statistics URL periods, refresh timing and comparison rows."

  alias Delivest.Analytics

  def period_selection(params, default_preset) do
    preset =
      if params["period"] in Analytics.presets(), do: params["period"], else: default_preset

    if preset == "custom" do
      case Analytics.validate_custom_period(params["from"], params["to"]) do
        {:ok, period} -> {preset, {:ok, period}}
        _ -> {preset, :invalid}
      end
    else
      {preset, :relative}
    end
  end

  def refresh_delay(pending?, attempts, current?) do
    cond do
      pending? and attempts >= 5 and current? -> 30_000
      pending? and attempts >= 5 -> nil
      pending? -> 2_000
      current? -> 30_000
      true -> nil
    end
  end

  def franchise_rows(rows, branches, period, metric) do
    names = Map.new(branches, &{&1.id, &1.name})

    rows
    |> Enum.map(fn row -> Map.put(row, :name, Map.get(names, row.branch_id, row.branch_id)) end)
    |> Analytics.branch_comparison_rows(period, metric)
  end
end
