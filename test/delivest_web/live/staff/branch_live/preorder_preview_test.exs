defmodule DelivestWeb.Staff.BranchLive.PreorderPreviewTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory
  import Phoenix.LiveViewTest

  alias Delivest.{Intake, LocalTime, Repo}
  alias Delivest.Identity.Branch.{BranchInfo, FulfillmentSettings}
  alias Delivest.Oms.Orders.ScheduleGuard

  @days_input ~s(input[name="branch_form[fulfillment][preorder_days]"])
  @outside_hours_input ~s(input[type=checkbox][name="branch_form[fulfillment][preorder_when_closed]"])

  setup %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    insert(:staff_branch, staff: staff, branch: branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: "Europe/Moscow",
      fulfillment: %FulfillmentSettings{delivery: false, pickup: true, dine_in: false}
    })

    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _html} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/preorders")
    %{conn: conn, view: view, staff: staff, branch: branch}
  end

  test "the preview follows unsaved horizons, handles errors and can be re-enabled", %{
    view: view,
    branch: branch
  } do
    today = LocalTime.today("Europe/Moscow")

    assert has_element?(view, "#branch-preorder-preview[data-state=available]")
    assert has_element?(view, "#branch-preorder-preview [data-method=pickup]")
    refute has_element?(view, "#branch-preorder-preview [data-method=delivery]")
    refute has_element?(view, "#branch-preorder-preview [data-method=dine_in]")
    assert preview_includes?(view, Date.add(today, 2))
    refute preview_includes?(view, Date.add(today, 3))

    change_preorders(view, %{preorder_days: "0"})
    refute preview_includes?(view, Date.add(today, 1))

    change_preorders(view, %{preorder_days: "30"})
    assert has_element?(view, "#branch-preorder-preview details")
    assert preview_includes?(view, Date.add(today, 30))
    refute preview_includes?(view, Date.add(today, 31))

    change_preorders(view, %{preorder_when_closed: "false"})
    change_preorders(view, %{preorder_enabled: "false"})
    assert has_element?(view, "#branch-preorder-preview[data-state=disabled]")
    refute has_element?(view, "#branch-preorder-preview [data-date]")
    assert :ok = ScheduleGuard.check(branch.id, nil)

    change_preorders(view, %{preorder_enabled: "true"})
    assert preview_includes?(view, Date.add(today, 30))
    assert has_element?(view, @days_input <> "[value='30']")
    assert has_element?(view, @outside_hours_input <> ":not([checked])")

    change_preorders(view, %{preorder_days: "31"})
    assert has_element?(view, "#branch-preorder-preview[data-state=invalid]")
    refute has_element?(view, "#branch-preorder-preview [data-date]")

    change_preorders(view, %{preorder_enabled: "false"})
    assert has_element?(view, "#branch-preorder-preview[data-state=disabled]")
    refute has_element?(view, "#branch-form-errors")

    change_preorders(view, %{preorder_enabled: "true"})
    assert has_element?(view, "#branch-preorder-preview[data-state=invalid]")

    assert has_element?(view, @days_input <> "[value='31'][aria-invalid=true]")

    view |> form("#branch-form") |> render_submit()
    assert_push_event(view, "staff:form-failed", %{id: "branch-form"})
    assert Repo.get_by!(BranchInfo, branch_id: branch.id).fulfillment.preorder_days == 2
  end

  test "LiveView recovers hidden preorder inputs after a reconnect", %{view: view} do
    [target] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#branch-form")
      |> LazyHTML.attribute("phx-target")

    view
    |> with_target(String.to_integer(target))
    |> render_change("validate", %{
      "draft_generation" => hidden_value(view, "draft_generation"),
      "draft_context" => hidden_value(view, "draft_context"),
      "branch_form" => %{"fulfillment" => %{"preorder_enabled" => "false"}},
      "preorder_draft" => %{"preorder_days" => "11", "preorder_when_closed" => "false"}
    })

    assert has_element?(
             view,
             ~s(input[type=hidden][name="preorder_draft[preorder_days]"][value="11"])
           )

    refute has_element?(view, @days_input)

    change_preorders(view, %{preorder_enabled: "true"})
    assert has_element?(view, @days_input <> "[value='11']")
    assert has_element?(view, @outside_hours_input <> ":not([checked])")
  end

  defp hidden_value(view, name) do
    [_, value] = Regex.run(~r/name="#{name}" value="([^"]+)"/, render(view))
    value
  end

  test "intake changes update the preview without resetting its draft", %{
    view: view,
    branch: branch,
    staff: staff
  } do
    change_preorders(view, %{preorder_days: "5"})
    assert {:ok, %{mode: :paused}} = Intake.pause(staff, branch, 15)
    assert has_element?(view, "#branch-preorder-preview[data-state=paused]")
    refute has_element?(view, "#branch-preorder-preview [data-date]")
    assert {:error, {:branch_paused, _}} = ScheduleGuard.check(branch.id, nil)

    assert {:ok, %{mode: :normal}} = Intake.resume(staff, branch)
    assert has_element?(view, "#branch-preorder-preview[data-state=available]")
    assert has_element?(view, "#branch-preorders input[type=number][value='5']")
    assert :ok = ScheduleGuard.check(branch.id, nil)

    send(view.pid, :refresh_preorder_preview)
    assert has_element?(view, "#branch-preorders input[type=number][value='5']")
  end

  test "a saved switch controls scheduled order acceptance and preserves ASAP", %{
    conn: conn,
    view: view,
    branch: branch
  } do
    tomorrow = "Europe/Moscow" |> LocalTime.today() |> Date.add(1)
    requested = Date.to_iso8601(tomorrow) <> "T12:00"

    assert :ok = ScheduleGuard.check(branch.id, requested)
    change_preorders(view, %{preorder_days: "31", preorder_when_closed: "false"})
    change_preorders(view, %{preorder_enabled: "false"})
    assert has_element?(view, "#branch-preorder-preview[data-state=disabled]")
    assert {:error, {:live_redirect, _}} = view |> form("#branch-form") |> render_submit()

    assert {:error, :preorder_unavailable} = ScheduleGuard.check(branch.id, requested)
    assert :ok = ScheduleGuard.check(branch.id, nil)

    assert %{preorder_days: 2, preorder_when_closed: true} =
             Repo.get_by!(BranchInfo, branch_id: branch.id).fulfillment

    {:ok, view, _html} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/preorders")
    assert has_element?(view, "#branch-preorder-preview[data-state=disabled]")

    change_preorders(view, %{preorder_enabled: "true"})
    assert preview_includes?(view, tomorrow)
    assert {:error, {:live_redirect, _}} = view |> form("#branch-form") |> render_submit()

    assert :ok = ScheduleGuard.check(branch.id, requested)
  end

  defp change_preorders(view, fields) do
    view
    |> form("#branch-form", branch_form: %{fulfillment: fields})
    |> render_change()
  end

  defp preview_includes?(view, date) do
    has_element?(view, ~s(#branch-preorder-preview [data-date="#{Date.to_iso8601(date)}"]))
  end
end
