defmodule Delivest.Oms.Orders.ScheduleGuardTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{LocalTime, Repo}
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Oms.Orders.ScheduleGuard

  setup do
    Cachex.clear(:branch_cache)
    :ok
  end

  test "the same UTC moment can be open in one branch zone and closed in another" do
    moscow = branch_with(zone: "Europe/Moscow", hours: full_week())
    ekb = branch_with(zone: "Asia/Yekaterinburg", hours: every_day("09:00", "10:00"))

    # Tomorrow at 12:00 in Yekaterinburg is 10:00 in Moscow.
    at = tomorrow_at("12:00", "Asia/Yekaterinburg")

    assert :ok = ScheduleGuard.check(moscow.id, at)
    assert {:error, :cook_by_outside_hours} = ScheduleGuard.check(ekb.id, at)
  end

  test "a window that crosses midnight is open in the early morning" do
    branch = branch_with(zone: "Europe/Moscow", hours: every_day("22:00", "03:00"))
    at = tomorrow_at("01:00", "Europe/Moscow")

    assert :ok = ScheduleGuard.check(branch.id, at)
  end

  test "physical opening respects exceptions, overnight hours, and the exact boundary" do
    info = %BranchInfo{
      timezone: "Europe/Moscow",
      working_hours: every_day("22:00", "03:00"),
      special_hours: %{"2026-12-19" => %{"enabled" => false}}
    }

    assert ScheduleGuard.physical_open?(info, ~U[2026-12-18 23:00:00Z])
    refute ScheduleGuard.physical_open?(info, ~U[2026-12-19 00:00:00Z])

    assert ~U[2026-12-20 19:00:00Z] ==
             ScheduleGuard.next_opening(info, ~U[2026-12-19 00:00:00Z], ~U[2026-12-20 20:00:00Z])

    assert is_nil(
             ScheduleGuard.next_opening(info, ~U[2026-12-19 00:00:00Z], ~U[2026-12-20 19:00:00Z])
           )
  end

  test "a date exception replaces the weekly schedule" do
    branch = branch_with(zone: "Europe/Moscow", hours: full_week())
    at = tomorrow_at("12:00", "Europe/Moscow")
    date = at |> DateTime.shift_zone!("Europe/Moscow") |> DateTime.to_date()

    update_info(branch, %{
      special_hours: %{Date.to_iso8601(date) => %{"enabled" => false}}
    })

    assert {:error, :cook_by_outside_hours} = ScheduleGuard.check(branch.id, at)
  end

  test "an explicit intake cutoff can extend beyond physical closing and ends on the exact minute" do
    hours =
      Map.new(every_day("09:00", "10:00"), fn {day, schedule} ->
        {day, Map.put(schedule, "order_until", "12:00")}
      end)

    branch = branch_with(zone: "Europe/Moscow", hours: hours)

    assert :ok = ScheduleGuard.check(branch.id, tomorrow_at("11:59", "Europe/Moscow"))

    assert {:error, :cook_by_outside_hours} =
             ScheduleGuard.check(branch.id, tomorrow_at("12:00", "Europe/Moscow"))
  end

  test "a date exception cutoff can end intake before the branch closes" do
    zone = "Europe/Moscow"
    cutoff = tomorrow_at("11:00", zone)
    date = cutoff |> DateTime.shift_zone!(zone) |> Date.to_iso8601()
    branch = branch_with(zone: zone, hours: full_week())

    update_info(branch, %{
      special_hours: %{
        date => %{
          "enabled" => true,
          "open" => "09:00",
          "close" => "20:00",
          "order_until" => "11:00"
        }
      }
    })

    assert :ok = ScheduleGuard.check(branch.id, DateTime.add(cutoff, -1, :minute))
    assert {:error, :cook_by_outside_hours} = ScheduleGuard.check(branch.id, cutoff)
  end

  test "branches saved before preorder settings retain the existing schedule" do
    branch = branch_with(zone: "Europe/Moscow", hours: %{})

    Ecto.Adapters.SQL.query!(
      Repo,
      """
      UPDATE branch_info SET fulfillment = fulfillment - 'preorder_enabled' - 'preorder_days' - 'preorder_when_closed'
      WHERE branch_id::text = $1
      """,
      [branch.id]
    )

    assert :ok = ScheduleGuard.check(branch.id, tomorrow_at("12:00", "Europe/Moscow"))

    assert %{preorder_enabled: true, preorder_when_closed: true, preorder_days: 2} =
             Repo.get_by!(BranchInfo, branch_id: branch.id).fulfillment
  end

  test "disabling preorders does not block immediate orders or staff" do
    branch = branch_with(zone: "Europe/Moscow", hours: %{})
    update_info(branch, %{fulfillment: %{preorder_enabled: false}})
    at = tomorrow_at("12:00", "Europe/Moscow")
    assert :ok = ScheduleGuard.check(branch.id, nil)
    assert {:error, :preorder_unavailable} = ScheduleGuard.check(branch.id, at)
    assert :ok = ScheduleGuard.check(branch.id, at, source: "staff")
  end

  test "a closed branch may opt out of taking future orders until intake opens" do
    zone = "Asia/Yekaterinburg"
    today = Date.to_iso8601(LocalTime.today(zone))
    branch = branch_with(zone: zone, hours: %{}, special_hours: %{today => %{"enabled" => false}})
    at = tomorrow_at("12:00", zone)
    assert :ok = ScheduleGuard.check(branch.id, at)
    update_info(branch, %{fulfillment: %{preorder_when_closed: false}})
    assert {:error, :preorder_unavailable} = ScheduleGuard.check(branch.id, at)
    assert {:error, :branch_closed} = ScheduleGuard.check(branch.id, nil)
  end

  test "the horizon includes the entire last branch-local day and defaults to two days ahead" do
    zone = "Asia/Yekaterinburg"
    branch = branch_with(zone: zone, hours: %{})
    tomorrow = tomorrow_at("00:00", zone)
    third_day = DateTime.add(tomorrow, 2, :day)
    assert :ok = ScheduleGuard.check(branch.id, DateTime.add(third_day, -1, :minute))
    assert {:error, :preorder_unavailable} = ScheduleGuard.check(branch.id, third_day)
    update_info(branch, %{fulfillment: %{preorder_days: 0}})
    assert {:error, :preorder_unavailable} = ScheduleGuard.check(branch.id, tomorrow)
    update_info(branch, %{fulfillment: %{preorder_days: 30}})
    assert :ok = ScheduleGuard.check(branch.id, DateTime.add(tomorrow, 29, :day))

    assert {:error, :preorder_unavailable} =
             ScheduleGuard.check(branch.id, DateTime.add(tomorrow, 30, :day))
  end

  test "a manual pause rejects an otherwise valid future slot" do
    branch = branch_with(zone: "Europe/Moscow", hours: full_week())
    at = tomorrow_at("12:00", "Europe/Moscow")

    update_info(branch, %{
      intake: %{
        paused_until: DateTime.utc_now() |> DateTime.add(2, :hour) |> DateTime.truncate(:second),
        pause_reason: "Kitchen"
      }
    })

    assert {:error, {:branch_paused, %{mode: :paused}}} = ScheduleGuard.check(branch.id, at)
  end

  test "a time in the past is rejected" do
    branch = branch_with(zone: "Europe/Moscow", hours: full_week())
    at = DateTime.utc_now() |> DateTime.add(-5, :minute)

    assert {:error, :cook_by_in_past} = ScheduleGuard.check(branch.id, at)
  end

  test "a slot must leave enough lead time from opening or from now" do
    branch = branch_with(zone: "Europe/Moscow", hours: every_day("10:00", "22:00"))
    before_opening = [now: ~U[2026-12-14 06:00:00Z], lead_minutes: 25]
    already_open = [now: ~U[2026-12-14 07:10:30Z], lead_minutes: 25]

    assert {:error, :preorder_unavailable} =
             ScheduleGuard.check(branch.id, "2026-12-14T10:24", before_opening)

    assert :ok = ScheduleGuard.check(branch.id, "2026-12-14T10:25", before_opening)

    delivery = Keyword.put(before_opening, :lead_minutes, 25 + 35)

    assert {:error, :preorder_unavailable} =
             ScheduleGuard.check(branch.id, "2026-12-14T10:59", delivery)

    assert :ok = ScheduleGuard.check(branch.id, "2026-12-14T11:00", delivery)

    assert {:error, :preorder_unavailable} =
             ScheduleGuard.check(branch.id, "2026-12-14T10:35", already_open)

    assert :ok = ScheduleGuard.check(branch.id, "2026-12-14T10:36", already_open)

    assert {:error, :cook_by_outside_hours} =
             ScheduleGuard.check(branch.id, "2026-12-14T22:00", before_opening)
  end

  test "a date exception leaves yesterday's night shift open until the exact cutoff" do
    branch =
      branch_with(
        zone: "Europe/Moscow",
        hours: every_day("22:00", "03:00"),
        special_hours: %{"2026-12-15" => %{"enabled" => false}}
      )

    opts = [now: ~U[2026-12-14 23:30:00Z], lead_minutes: 25]

    assert :ok = ScheduleGuard.check(branch.id, "2026-12-15T02:59", opts)

    assert {:error, :cook_by_outside_hours} =
             ScheduleGuard.check(branch.id, "2026-12-15T03:00", opts)

    assert {:error, :cook_by_outside_hours} =
             ScheduleGuard.check(branch.id, "2026-12-15T22:30", opts)
  end

  test "ASAP can extend past closing only with an explicit order cutoff" do
    hours = every_day("10:00", "22:00")
    branch = branch_with(zone: "Europe/Moscow", hours: hours)

    assert :ok =
             ScheduleGuard.check(branch.id, nil, now: ~U[2026-12-14 18:34:00Z], lead_minutes: 25)

    assert {:error, :branch_closed} =
             ScheduleGuard.check(branch.id, nil, now: ~U[2026-12-14 18:34:30Z], lead_minutes: 25)

    opts = [now: ~U[2026-12-14 18:50:00Z], lead_minutes: 25]

    assert {:error, :branch_closed} = ScheduleGuard.check(branch.id, nil, opts)

    hours =
      Map.new(hours, fn {day, schedule} -> {day, Map.put(schedule, "order_until", "22:00")} end)

    update_info(branch, %{working_hours: hours})

    assert :ok = ScheduleGuard.check(branch.id, nil, opts)
  end

  test "an uninterrupted schedule carries preparation across local midnight" do
    branch = branch_with(zone: "Europe/Moscow", hours: every_day("00:00", "24:00"))
    opts = [now: ~U[2026-12-14 20:50:00Z], lead_minutes: 25]

    assert :ok = ScheduleGuard.check(branch.id, nil, opts)
    assert :ok = ScheduleGuard.check(branch.id, "2026-12-15T00:15", opts)

    update_info(branch, %{fulfillment: %{preorder_days: 0}})

    assert {:error, :preorder_unavailable} =
             ScheduleGuard.check(branch.id, "2026-12-15T00:15", opts)
  end

  test "a time skipped by a clock change is rejected and lead time uses elapsed minutes" do
    branch = branch_with(zone: "Europe/Berlin", hours: %{})
    opts = [now: ~U[2027-03-28 00:55:00Z], lead_minutes: 25]

    assert {:error, :cook_by_outside_hours} =
             ScheduleGuard.check(branch.id, "2027-03-28T02:30", opts)

    assert {:error, :preorder_unavailable} =
             ScheduleGuard.check(branch.id, "2027-03-28T03:19", opts)

    assert :ok = ScheduleGuard.check(branch.id, "2027-03-28T03:20", opts)
  end

  test "a repeated local time without an offset means its first occurrence" do
    branch = branch_with(zone: "Europe/Berlin", hours: %{})

    assert :ok =
             ScheduleGuard.check(branch.id, "2027-10-31T02:30", now: ~U[2027-10-31 00:10:00Z])

    assert {:error, :cook_by_in_past} =
             ScheduleGuard.check(branch.id, "2027-10-31T02:30", now: ~U[2027-10-31 01:10:00Z])
  end

  test "a branch without its own zone uses the franchise one" do
    branch = branch_with(zone: nil, hours: full_week())
    at = tomorrow_at("12:00", "Europe/Moscow")

    assert LocalTime.timezone(branch.id) == "Europe/Moscow"
    assert :ok = ScheduleGuard.check(branch.id, at)
  end

  defp branch_with(opts) do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: Keyword.get(opts, :zone),
      working_hours: Keyword.fetch!(opts, :hours),
      special_hours: Keyword.get(opts, :special_hours, %{})
    })

    Cachex.clear(:branch_cache)
    branch
  end

  defp update_info(branch, attrs) do
    info = Repo.get_by!(BranchInfo, branch_id: branch.id)

    changes = BranchInfo.changeset(info, attrs)

    changes =
      if Map.has_key?(attrs, :special_hours) do
        Ecto.Changeset.put_change(changes, :special_hours, attrs.special_hours)
      else
        changes
      end

    Repo.update!(changes)

    Cachex.clear(:branch_cache)
  end

  defp full_week, do: every_day("00:00", "23:59")

  defp every_day(open, close) do
    Map.new(
      ~w(monday tuesday wednesday thursday friday saturday sunday),
      &{&1, %{"enabled" => true, "open" => open, "close" => close}}
    )
  end

  defp tomorrow_at(time, zone) do
    date = LocalTime.today(zone) |> Date.add(1)
    LocalTime.naive_to_utc(NaiveDateTime.new!(date, Time.from_iso8601!(time <> ":00")), zone)
  end
end
