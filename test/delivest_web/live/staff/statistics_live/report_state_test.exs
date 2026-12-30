defmodule DelivestWeb.Staff.StatisticsLive.ReportStateTest do
  use ExUnit.Case, async: true

  alias DelivestWeb.Staff.StatisticsLive.ReportState

  test "period selection preserves a valid URL range and rejects invalid dates" do
    assert {"month", :relative} = ReportState.period_selection(%{}, "month")

    assert {"custom", {:ok, {~D[2026-12-01], ~D[2026-12-30]}}} =
             ReportState.period_selection(
               %{"period" => "custom", "from" => "2026-12-01", "to" => "2026-12-30"},
               "today"
             )

    assert {"custom", :invalid} =
             ReportState.period_selection(
               %{"period" => "custom", "from" => "2026-02-01", "to" => "2026-02-31"},
               "today"
             )
  end

  test "pending refreshes back off and stop for historical ranges" do
    assert ReportState.refresh_delay(true, 0, false) == 2_000
    assert ReportState.refresh_delay(true, 5, false) == nil
    assert ReportState.refresh_delay(true, 5, true) == 30_000
    assert ReportState.refresh_delay(false, 0, true) == 30_000
    assert ReportState.refresh_delay(false, 0, false) == nil
  end
end
