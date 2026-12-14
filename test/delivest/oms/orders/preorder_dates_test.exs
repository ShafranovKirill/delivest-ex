defmodule Delivest.Oms.Orders.PreorderDatesTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{LocalTime, Repo}
  alias Delivest.Identity.Branch.{BranchInfo, FulfillmentSettings}
  alias Delivest.Oms.Orders.ScheduleGuard

  test "opening, preparation and travel match the order check" do
    info = branch_info(hours: every_day("10:00", "22:00"))
    now = ~U[2026-12-14 06:00:00Z]

    assert [{~D[2026-12-14], [pickup: pickup, delivery: delivery]} | _] =
             ScheduleGuard.preorder_dates(info, now, pickup: 25, delivery: 60)

    assert local_time(pickup) == "10:25"
    assert local_time(delivery) == "11:00"
    assert_first_accepted(info, pickup, now, 25)
    assert_first_accepted(info, delivery, now, 60)

    open_now = ~U[2026-12-14 08:00:45Z]

    assert [{~D[2026-12-14], [pickup: pickup]} | _] =
             ScheduleGuard.preorder_dates(info, open_now, pickup: 25)

    assert local_time(pickup) == "11:26"
    assert_first_accepted(info, pickup, open_now, 25)
  end

  test "a date exception leaves the previous night shift and cancels today's shift" do
    info =
      branch_info(
        hours: every_day("22:00", "03:00"),
        special: %{"2026-12-15" => %{"enabled" => false}}
      )

    now = ~U[2026-12-14 23:30:00Z]

    assert [{~D[2026-12-15], [pickup: pickup]}, {~D[2026-12-16], _}, {~D[2026-12-17], _}] =
             ScheduleGuard.preorder_dates(info, now, pickup: 25)

    assert local_time(pickup) == "02:55"
    assert_first_accepted(info, pickup, now, 25)
    assert :ok = check(info, "2026-12-15T02:59", now, 25)
    assert {:error, :cook_by_outside_hours} = check(info, "2026-12-15T03:00", now, 25)
    assert {:error, :cook_by_outside_hours} = check(info, "2026-12-15T22:25", now, 25)
  end

  test "the earliest slot advances immediately after the minute boundary" do
    info = branch_info(hours: every_day("10:00", "22:00"))
    boundary = ~U[2026-12-14 08:00:00Z]
    after_boundary = DateTime.add(boundary, 1, :second)

    assert [{~D[2026-12-14], [pickup: before]} | _] =
             ScheduleGuard.preorder_dates(info, boundary, pickup: 25)

    assert [{~D[2026-12-14], [pickup: after_tick]} | _] =
             ScheduleGuard.preorder_dates(info, after_boundary, pickup: 25)

    assert local_time(before) == "11:25"
    assert local_time(after_tick) == "11:26"
    assert_first_accepted(info, before, boundary, 25)
    assert_first_accepted(info, after_tick, after_boundary, 25)
  end

  test "adjacent shifts carry preparation across midnight and closed dates do not" do
    shifts = %{"monday" => shift("22:00", "00:00"), "tuesday" => shift("00:00", "03:00")}
    now = ~U[2026-12-14 20:50:00Z]
    adjacent = branch_info(hours: shifts)
    closed = branch_info(hours: Map.delete(shifts, "monday"))

    for {info, expected} <- [{adjacent, "00:15"}, {closed, "00:25"}] do
      assert [{~D[2026-12-15], [pickup: pickup]}] =
               ScheduleGuard.preorder_dates(info, now, pickup: 25)

      assert local_time(pickup) == expected
      assert_first_accepted(info, pickup, now, 25)
    end
  end

  test "spring slots use elapsed minutes and will not show the skipped hour" do
    info = branch_info(zone: "Europe/Berlin")
    now = ~U[2027-03-28 00:55:00Z]

    assert [{~D[2027-03-28], [pickup: pickup]} | _] =
             ScheduleGuard.preorder_dates(info, now, pickup: 25)

    assert local_time(pickup) == "03:20"
    assert_first_accepted(info, pickup, now, 25)
    assert {:error, :cook_by_outside_hours} = check(info, "2027-03-28T02:30", now, 25)
  end

  test "autumn slots show the first resolution of an ambiguous minute only" do
    info = branch_info(zone: "Europe/Berlin")
    now = ~U[2027-10-31 00:20:00Z]

    assert [{~D[2027-10-31], [pickup: pickup]} | _] =
             ScheduleGuard.preorder_dates(info, now, pickup: 10)

    assert local_time(pickup) == "02:30"
    assert DateTime.shift_zone!(pickup, "Etc/UTC") == ~U[2027-10-31 00:30:00Z]
    assert_first_accepted(info, pickup, now, 10)

    repeated_hour = ~U[2027-10-31 01:29:00Z]

    assert [{~D[2027-10-31], [pickup: pickup]} | _] =
             ScheduleGuard.preorder_dates(info, repeated_hour, pickup: 1)

    assert local_time(pickup) == "03:00"
    assert_first_accepted(info, pickup, repeated_hour, 1)
  end

  test "horizons count local dates and obey the outside-hours switch" do
    now = ~U[2026-12-13 22:30:00Z]

    for days <- [0, 2, 30] do
      info = branch_info(settings: %FulfillmentSettings{preorder_days: days})
      dates = ScheduleGuard.preorder_dates(info, now, pickup: 25)
      last = Date.add(~D[2026-12-14], days)
      assert length(dates) == days + 1
      assert {^last, [pickup: pickup]} = List.last(dates)
      assert :ok = check(info, LocalTime.input(pickup, info), now, 25)

      assert {:error, :preorder_unavailable} =
               check(info, Date.to_iso8601(Date.add(last, 1)) <> "T12:00", now, 25)
    end

    closed =
      branch_info(
        hours: every_day("10:00", "22:00"),
        settings: %FulfillmentSettings{preorder_when_closed: false}
      )

    assert ScheduleGuard.preorder_dates(closed, now, pickup: 25) == []
    assert {:error, :preorder_unavailable} = check(closed, "2026-12-14T11:00", now, 25)
  end

  defp branch_info(opts) do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: Keyword.get(opts, :zone, "Europe/Moscow"),
      working_hours: Keyword.get(opts, :hours, %{}),
      special_hours: Keyword.get(opts, :special, %{}),
      fulfillment: Keyword.get(opts, :settings, %FulfillmentSettings{})
    })
  end

  defp assert_first_accepted(info, slot, now, minutes) do
    assert :ok = check(info, LocalTime.input(slot, info), now, minutes)

    previous_minute = slot |> DateTime.add(-1, :minute) |> LocalTime.input(info)
    assert {:error, _} = check(info, previous_minute, now, minutes)
  end

  defp check(info, input, now, lead_minutes),
    do: ScheduleGuard.check(info.branch_id, input, now: now, lead_minutes: lead_minutes)

  defp local_time(time), do: Calendar.strftime(time, "%H:%M")

  defp every_day(open, close) do
    Map.new(
      ~w(monday tuesday wednesday thursday friday saturday sunday),
      &{&1, shift(open, close)}
    )
  end

  defp shift(open, close), do: %{"enabled" => true, "open" => open, "close" => close}
end
