defmodule Delivest.Oms.Orders.Athena04TimeFixtureTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{Fulfillment, Repo}
  alias Delivest.Identity.Branches
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Oms.Orders.ScheduleGuard

  @fixture "test/fixtures/athena04.json"

  setup do
    Cachex.clear(:branch_cache)
    :ok
  end

  test "fixed client, organization and branch dates use the branch schedule" do
    for row <- fixture()["time_cases"] do
      {:ok, now, 0} = DateTime.from_iso8601(row["now_utc"])

      for {zone_key, date_key} <- [
            {"organization_timezone", "organization_date"},
            {"branch_timezone", "branch_date"},
            {"client_timezone", "client_date"}
          ],
          Map.has_key?(row, date_key) do
        assert now
               |> DateTime.shift_zone!(row[zone_key])
               |> DateTime.to_date()
               |> Date.to_iso8601() ==
                 row[date_key]
      end

      branch = insert(:branch)

      Repo.insert!(%BranchInfo{
        branch_id: branch.id,
        timezone: row["branch_timezone"],
        working_hours: hours(row["working_hours"]),
        special_hours: row["special_hours"] || %{}
      })

      Cachex.clear(:branch_cache)
      assert Fulfillment.check(branch.id, :pickup) == :ok

      result =
        ScheduleGuard.check(branch.id, row["cook_by_local"],
          now: now,
          lead_minutes: row["lead_minutes"]
        )

      expected =
        if row["expected"] == "ok",
          do: :ok,
          else: {:error, String.to_existing_atom(row["expected"])}

      assert result == expected, row["id"]
    end
  end

  test "removing a fulfillment method is checked independently of a valid slot" do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: "Europe/Moscow",
      working_hours: hours("all_day")
    })

    assert :ok = ScheduleGuard.check(branch.id, "2026-12-15T12:00", now: ~U[2026-12-14 06:00:00Z])
    assert Fulfillment.check(branch.id, :delivery) == :ok

    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))

    assert {:ok, _} =
             Branches.update_branch(admin, branch, %{}, %{"fulfillment" => %{"delivery" => false}})

    assert Fulfillment.check(branch.id, :delivery) == {:error, :fulfillment_unavailable}
    assert Fulfillment.check(branch.id, :pickup) == :ok
  end

  defp fixture, do: @fixture |> File.read!() |> Jason.decode!()

  defp hours("all_day") do
    Map.new(~w(monday tuesday wednesday thursday friday saturday sunday), fn day ->
      {day, %{"enabled" => true, "open" => "00:00", "close" => "24:00"}}
    end)
  end

  defp hours(_), do: %{}
end
