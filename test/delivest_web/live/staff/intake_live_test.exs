defmodule DelivestWeb.Staff.IntakeLiveTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory
  import Phoenix.LiveViewTest

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Intake

  test "the operator changes load, pauses and resumes intake from branch settings", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    Delivest.Repo.insert!(%BranchInfo{branch_id: branch.id, delivery_time: 40})
    staff = insert(:staff, role: insert(:role, permissions: ["orders.read", "orders.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, orders, _html} = live(conn, ~p"/staff/b/#{branch}/orders")
    {:ok, branches, _html} = live(conn, ~p"/staff/branches")

    assert has_element?(branches, "#branch-edit-#{branch.id}")

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/#{branch.slug}/edit")
    {:ok, second_settings, _html} = live(conn, ~p"/staff/branches/#{branch.slug}/edit")
    assert has_element?(orders, "#intake-menu")
    assert has_element?(lv, "#intake-menu[aria-controls='intake-dialog']")

    orders
    |> form("#intake-load-form", %{"minutes" => "20", "duration" => "30"})
    |> render_submit()

    assert %{mode: :load, extra_minutes: 20} = Intake.status(branch.id)

    assert has_element?(
             lv,
             "#intake-dialog #intake-pause-form[phx-submit*='intake_pause']"
           )

    lv
    |> form("#intake-pause-form", %{"duration" => "30", "reason" => "поломка"})
    |> render_submit()

    refute Intake.accepting?(branch.id)
    refute has_element?(orders, "#intake-plate")
    assert has_element?(lv, "#intake-dialog #intake-status", "поломка")
    assert has_element?(second_settings, "#intake-dialog #intake-resume")
    assert has_element?(orders, "#intake-resume")

    lv |> element("#intake-resume") |> render_click()
    refute has_element?(lv, "#intake-status")
    assert Intake.accepting?(branch.id)
    refute has_element?(second_settings, "#intake-status")

    reader = insert(:staff, role: insert(:role, permissions: ["orders.read"]))
    insert(:staff_branch, staff: reader, branch: branch)
    reader_conn = init_test_session(recycle(conn), %{"staff_id" => reader.id})

    assert {:error, {:live_redirect, %{to: "/staff/branches"}}} =
             live(reader_conn, ~p"/staff/branches/#{branch.slug}/edit")

    assert Intake.accepting?(branch.id)
  end
end
