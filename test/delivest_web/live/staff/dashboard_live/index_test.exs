defmodule DelivestWeb.Staff.DashboardLive.IndexTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias DelivestWeb.Staff.DashboardLive.Index

  describe "hourly chart rows" do
    test "trims to active bounds and keeps internal zero hours" do
      today = [%{hour: 9, orders: 2, revenue: 1_000}, %{hour: 11, orders: 1, revenue: 500}]

      assert Index.hourly_rows(today, [], 12) == [
               %{hour: 9, orders: 2, yesterday_orders: 0, revenue: 1_000},
               %{hour: 10, orders: 0, yesterday_orders: 0, revenue: 0},
               %{hour: 11, orders: 1, yesterday_orders: 0, revenue: 500}
             ]
    end

    test "aligns today and yesterday by local hour" do
      today = [%{hour: 8, orders: 1, revenue: 300}]
      yesterday = [%{hour: 10, orders: 4, revenue: 1_200}]

      assert Index.hourly_rows(today, yesterday, 12) == [
               %{hour: 8, orders: 1, yesterday_orders: 0, revenue: 300},
               %{hour: 9, orders: 0, yesterday_orders: 0, revenue: 0},
               %{hour: 10, orders: 0, yesterday_orders: 4, revenue: 0}
             ]
    end

    test "keeps yesterday-only future hours and masks today's values" do
      today = [%{hour: 18, orders: 5, revenue: 2_000}]
      yesterday = [%{hour: 14, orders: 2, revenue: 900}]

      assert Index.hourly_rows(today, yesterday, 12) == [
               %{hour: 14, orders: nil, yesterday_orders: 2, revenue: nil}
             ]
    end

    test "returns no rows when neither day has orders" do
      today = [%{hour: 7, orders: 0, revenue: 0}]
      yesterday = [%{hour: 8, orders: 0, revenue: 0}]
      assert Index.hourly_rows(today, yesterday, 12) == []
    end
  end

  describe "dashboard page" do
    test "unscoped dashboard resolves the working branch and keeps its hourly state",
         %{
           conn: conn
         } do
      branch = insert(:branch)

      staff =
        insert(:staff,
          role: insert(:role, permissions: ["franchise.read", "statistics.read"])
        )

      insert(:staff_branch, staff: staff, branch: branch)
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      expected = "/staff/b/#{branch.slug}/dashboard"

      assert {:error, {:redirect, %{to: ^expected}}} =
               live(conn, ~p"/staff/dashboard")

      expected_period = expected <> "?from=2026-12-01&period=custom&to=2026-12-07"

      assert {:error, {:redirect, %{to: ^expected_period}}} =
               live(
                 conn,
                 "/staff/dashboard?period=custom&from=2026-12-01&to=2026-12-07&branch_id=forged"
               )

      {:ok, local, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")
      assert has_element?(local, "#dashboard-hourly-empty")
      refute has_element?(local, "#dashboard-orders-by-hour-plot")
      refute has_element?(local, "#dashboard-order-heatmap")
      refute has_element?(local, "#statistics-heatmap-chart")
    end

    test "hourly comparison remains visible when only yesterday has orders", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["statistics.read"]))
      insert(:staff_branch, staff: staff, branch: branch)
      zone = Delivest.LocalTime.timezone(branch.id)
      yesterday = Date.add(Delivest.LocalTime.today(zone), -1)
      at = DateTime.new!(yesterday, ~T[12:00:00], zone) |> DateTime.shift_zone!("Etc/UTC")

      Delivest.OrderFixtures.order_fixture(branch.id)
      |> Ecto.Changeset.change(inserted_at: at)
      |> Delivest.Repo.update!()

      conn = init_test_session(conn, %{"staff_id" => staff.id})
      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")

      assert has_element?(view, "#dashboard-hourly-empty")
      assert has_element?(view, "#dashboard-orders-by-hour-plot[data-chart*='yesterday_orders']")
    end

    test "refreshing orders preserves an in-progress dashboard layout", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["orders.read"]))
      insert(:staff_branch, staff: staff, branch: branch)
      original = Delivest.OrderFixtures.order_fixture(branch.id)
      conn = init_test_session(conn, %{"staff_id" => staff.id})

      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")
      assert has_element?(view, "#dashboard-latest-table tbody #dashboard-order-#{original.id}")

      view |> element("#dashboard-edit") |> render_click()
      view |> element("#dashboard-widget-visible-in_work") |> render_click()
      refute has_element?(view, "#dashboard-widget-visible-in_work[checked]")

      new_order = Delivest.OrderFixtures.order_fixture(branch.id)
      send(view.pid, :reload)

      assert has_element?(view, "#dashboard-latest-table tbody #dashboard-order-#{new_order.id}")
      assert has_element?(view, "#dashboard-catalog")
      refute has_element?(view, "#dashboard-widget-visible-in_work[checked]")

      view |> element("#dashboard-cancel") |> render_click()
      assert has_element?(view, "#dashboard-widget-in_work")
    end

    test "redirects unauthenticated staff to login", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/staff/auth/login"}}} =
               live(conn, ~p"/staff/b/#{insert(:branch)}/dashboard")
    end

    test "renders dashboard for authenticated staff in an active branch", %{conn: conn} do
      branch = insert(:branch, name: "Main Branch")
      staff = insert(:staff)
      insert(:staff_branch, staff: staff, branch: branch)

      conn =
        init_test_session(conn, %{
          "staff_id" => staff.id,
          "active_branch_id" => branch.id
        })

      {:ok, _lv, html} = live(conn, ~p"/staff/b/#{branch}/dashboard")

      assert html =~ "Dashboard"
      assert html =~ "Log out"
    end

    test "shows today's sales and latest orders", %{conn: conn} do
      branch = insert(:branch, name: "Main Branch")
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      insert(:staff_branch, staff: staff, branch: branch)
      order = Delivest.OrderFixtures.order_fixture(branch.id, price: 45_000)

      conn =
        init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, lv, html} = live(conn, ~p"/staff/b/#{branch}/dashboard")

      assert html =~ "450 ₽"
      assert has_element?(lv, "#dashboard-order-#{order.id}")

      assert has_element?(
               lv,
               ~s{#dashboard-order-#{order.id} a[href="/staff/b/#{branch.slug}/orders/#{order.id}"]}
             )

      second = Delivest.OrderFixtures.order_fixture(branch.id, price: 5000)

      send(lv.pid, :reload)
      assert has_element?(lv, "#dashboard-order-#{second.id}")
      assert render(lv) =~ "500 ₽"
    end
  end

  describe "header" do
    setup %{conn: conn} do
      branch = insert(:branch, name: "Main Branch")
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      insert(:staff_branch, staff: staff, branch: branch)

      conn =
        init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      %{conn: conn, branch: branch}
    end

    test "counts orders awaiting confirmation live", %{conn: conn, branch: branch} do
      Delivest.OrderFixtures.order_fixture(branch.id, price: 10_000)
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/dashboard")

      assert has_element?(lv, "#new-orders-notifier[hidden][data-count='1']")

      Delivest.OrderFixtures.order_fixture(branch.id, price: 10_000)
      assert has_element?(lv, "#new-orders-notifier[hidden][data-count='2']")
      refute has_element?(lv, "#header-new-orders")
    end

    test "dashboard shows current attention counts and links to the branch's problem orders", %{
      conn: conn,
      branch: branch
    } do
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/dashboard")
      assert has_element?(lv, "#dashboard-attention-empty")
      refute has_element?(lv, "#dashboard-alert-problem")

      order = Delivest.OrderFixtures.order_fixture(branch.id, price: 10_000)

      order
      |> Ecto.Changeset.change(
        crm: %Delivest.Oms.Order.CrmSync{provider: "frontpad", status: "failed"}
      )
      |> Delivest.Repo.update!()

      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/dashboard")
      assert has_element?(lv, "#dashboard-alert-problem", "1")
      assert has_element?(lv, ~s(#dashboard-alert-problem a[href*="problem=true"]))
      assert has_element?(lv, ~s(#dashboard-alert-waiting a[href*="status=created"]))
      assert has_element?(lv, ~s(#dashboard-alert-ready a[href*="status=ready"]))
    end

    test "profile controls stay in the sidebar and scope lives in the header", %{
      conn: conn,
      branch: branch
    } do
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/dashboard")

      assert has_element?(lv, "#staff-profile-trigger[aria-expanded='false']")
      assert has_element?(lv, "#staff-profile-menu a[href='/staff/auth/log_out']")
      assert has_element?(lv, "#staff-header #header-branch-static")
      refute has_element?(lv, "#main-sidebar #header-branch")
      refute has_element?(lv, "#staff-header #sidebar-toggle")
    end

    test "theme switch lives in the user menu and new order is not in the header", %{
      conn: conn,
      branch: branch
    } do
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/dashboard")

      assert has_element?(lv, "#staff-profile-menu #header-theme-dark")
      assert has_element?(lv, "#staff-profile-menu #header-theme-light")
      assert has_element?(lv, "#staff-header #staff-header-page-title")
      assert has_element?(lv, "main #staff-page-header h2")
      assert render(element(lv, "#staff-page-header")) =~ "Today"
      refute has_element?(lv, "#staff-header #command-palette-trigger")
      refute has_element?(lv, "#main-sidebar #command-palette-trigger")
    end
  end
end
