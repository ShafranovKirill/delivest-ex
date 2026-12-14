defmodule DelivestWeb.Staff.BranchLive.TimingTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory
  import Phoenix.LiveViewTest

  alias Delivest.{Relations, Repo}
  alias Delivest.Oms.OrderTiming

  test "discard restores the latest acknowledged timing and clears errors", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/timing")

    view
    |> form("#branch-timing-form", timing: %{fixed_delivery_minutes: "47"})
    |> render_submit()

    assert_push_event(view, "staff:form-saved", %{id: "branch-timing-form"})

    view
    |> form("#branch-timing-form", timing: %{fixed_delivery_minutes: "700"})
    |> render_submit()

    assert_push_event(view, "staff:form-failed", %{id: "branch-timing-form"})
    assert has_element?(view, "#timing_fixed_delivery_minutes[aria-invalid=true][value='700']")
    assert OrderTiming.fixed_minutes(branch.id) == 47

    view |> element("#branch-timing-form-discard") |> render_click()
    assert_push_event(view, "staff:settings-reset", %{id: "branch-timing-form"})
    assert has_element?(view, "#timing_fixed_delivery_minutes[value='47']")
    refute has_element?(view, "#timing_fixed_delivery_minutes[aria-invalid]")
  end

  test "one editor saves branch and delivery rules and zones link to it", %{conn: conn} do
    branch = insert(:branch)
    category = insert(:category, name: "Pizza")
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, branch_view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/timing")
    assert has_element?(branch_view, "#branch-timing-form")

    branch_view
    |> form("#branch-timing-form", timing: %{mode: "calculated"})
    |> render_change()

    assert has_element?(branch_view, "table #timing_kitchen_minutes")
    assert has_element?(branch_view, "table #timing-category-#{category.id}")
    refute has_element?(branch_view, "#timing-add-category")
    assert has_element?(branch_view, "#timing_travel_minutes")

    branch_view |> element("#timing-advanced summary") |> render_click()
    assert has_element?(branch_view, "#timing-advanced[open]")

    branch_view
    |> form("#branch-timing-form", timing: %{kitchen_minutes: "21"})
    |> render_change()

    assert has_element?(branch_view, "#timing-advanced[open]")

    {:ok, delivery_view, _} = live(conn, ~p"/staff/b/#{branch}/delivery/zones")

    assert has_element?(delivery_view, ~s(a[href="/staff/branches/#{branch.slug}/edit/timing"]))
    refute has_element?(delivery_view, "#delivery-timing-form")

    branch_view
    |> form("#branch-timing-form",
      timing: %{
        mode: "calculated",
        fixed_delivery_minutes: "45",
        kitchen_minutes: "20",
        packing_minutes: "3",
        travel_minutes: "22",
        category_minutes: %{category.id => "12"}
      }
    )
    |> render_submit()

    assert %{mode: :calculated, kitchen_minutes: 20, packing_minutes: 3, travel_minutes: 22} =
             OrderTiming.get(branch.id)

    assert OrderTiming.get(branch.id).category_minutes == %{category.id => 12}

    assert OrderTiming.fixed_minutes(branch.id) == 45

    branch_view
    |> form("#branch-timing-form", timing: %{mode: "fixed", fixed_delivery_minutes: "50"})
    |> render_submit()

    assert %{mode: :fixed, kitchen_minutes: 20, packing_minutes: 3, travel_minutes: 22} =
             OrderTiming.get(branch.id)

    assert OrderTiming.fixed_minutes(branch.id) == 50

    branch_view
    |> form("#branch-timing-form", timing: %{mode: "calculated"})
    |> render_change()

    branch_view
    |> form("#branch-timing-form",
      timing: %{mode: "calculated", category_minutes: %{category.id => ""}}
    )
    |> render_submit()

    assert OrderTiming.get(branch.id).category_minutes == %{}
  end

  test "delivery-only staff can edit travel and the common estimate without changing kitchen rules",
       %{conn: conn} do
    branch = insert(:branch)
    category = insert(:category)
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    {:ok, _} =
      OrderTiming.update(admin, branch.id, %{
        mode: "calculated",
        packing_minutes: "7",
        category_minutes: %{category.id => "12"}
      })

    staff = insert(:staff, role: insert(:role, permissions: ~w(delivery.read delivery.update)))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/timing")
    view |> form("#branch-timing-form", timing: %{mode: "calculated"}) |> render_change()
    refute has_element?(view, "#timing_kitchen_minutes")
    assert has_timing_default?(view, "timing[travel_minutes]")
    refute has_timing_default?(view, "timing[kitchen_minutes]")
    refute has_timing_default?(view, "timing[packing_minutes]")
    refute has_timing_default?(view, "timing[category_minutes]")
    refute render(view) =~ category.id
    original_kitchen = OrderTiming.get(branch.id).kitchen_minutes

    view
    |> element("#branch-timing-form")
    |> render_submit(%{
      "timing" => %{"mode" => "calculated", "travel_minutes" => "17", "kitchen_minutes" => "88"}
    })

    assert %{travel_minutes: 17, kitchen_minutes: ^original_kitchen} = OrderTiming.get(branch.id)
  end

  test "branch-only staff cannot overwrite travel; a stale form preserves other changes", %{
    conn: conn
  } do
    branch = insert(:branch)
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    staff = insert(:staff, role: insert(:role, permissions: ~w(branches.read branches.update)))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, _} = OrderTiming.update(admin, branch.id, %{mode: "calculated"})
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/timing")
    refute has_element?(view, "#timing_travel_minutes")
    refute has_timing_default?(view, "timing[travel_minutes]")
    assert has_timing_default?(view, "timing[kitchen_minutes]")
    {:ok, _} = OrderTiming.update(admin, branch.id, %{travel_minutes: "31", packing_minutes: "8"})

    view
    |> element("#branch-timing-form")
    |> render_submit(%{"timing" => %{"kitchen_minutes" => "17", "travel_minutes" => "88"}})

    assert %{travel_minutes: 31, packing_minutes: 8, kitchen_minutes: 17} =
             OrderTiming.get(branch.id)
  end

  defp has_timing_default?(view, name) do
    has_element?(view, ~s(#branch-timing-form[data-staff-settings-defaults*="#{name}"]))
  end

  test "editing the same field concurrently asks the second operator to reload", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/timing")
    {:ok, _} = OrderTiming.update(staff, branch.id, %{fixed_delivery_minutes: "43"})

    view
    |> form("#branch-timing-form", timing: %{fixed_delivery_minutes: "50"})
    |> render_submit()

    assert OrderTiming.fixed_minutes(branch.id) == 43

    assert has_element?(
             view,
             ~s(#timing-reload[href="/staff/branches/#{branch.slug}/edit/timing"])
           )
  end

  test "delivery read-only staff can inspect the common rules", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["delivery.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/timing")
    assert has_element?(view, "#timing-mode-fixed[disabled]")
    refute has_element?(view, "#timing-save")
    before = OrderTiming.fixed_minutes(branch.id)

    view
    |> element("#branch-timing-form")
    |> render_submit(%{"timing" => %{"fixed_delivery_minutes" => "123"}})

    assert OrderTiming.fixed_minutes(branch.id) == before
  end
end
