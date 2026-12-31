defmodule DelivestWeb.Staff.StaffShellTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Features

  test "global header owns scope, search and mobile toggle; sidebar owns tasks and profile", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")

    assert has_element?(lv, "#main-sidebar #sidebar-home[href='/staff']")

    assert has_element?(
             lv,
             "#staff-header #header-branch-static .staff-branch-mark"
           )

    assert has_element?(
             lv,
             "#header-branch-static .staff-franchise-name",
             Delivest.Franchise.get_settings().name
           )

    assert has_element?(lv, "#header-branch-static .staff-branch-name", branch.name)
    assert has_element?(lv, "#main-sidebar:not(.border-r)")
    refute has_element?(lv, "#main-sidebar #sidebar-toggle")
    assert has_element?(lv, "#nav-section-main")
    assert has_element?(lv, "#sidebar-group-settings-toggle")
    assert has_element?(lv, "#sidebar-group-settings-toggle .staff-sidebar-disclosure")
    assert has_element?(lv, "#nav-section-main > #nav-section-settings")

    assert has_element?(
             lv,
             "#staff-header #header-branch-static"
           )

    refute has_element?(lv, "#staff-header #command-palette-trigger")
    assert has_element?(lv, "#staff-header #header-sidebar-toggle[data-sidebar-toggle]")
    assert has_element?(lv, "#staff-header:not(.border-b)")
    assert has_element?(lv, "#staff-header #header-sidebar-toggle[aria-controls=main-sidebar]")
    assert has_element?(lv, "#staff-header #staff-header-separator[aria-hidden='true']")
    refute has_element?(lv, "#staff-header #header-branch .staff-branch-trigger")
    refute has_element?(lv, "#main-sidebar #header-branch")
    refute has_element?(lv, "#main-sidebar #command-palette-trigger")
    assert has_element?(lv, "#staff-profile-trigger[aria-expanded='false']")
    assert has_element?(lv, "#staff-profile-menu[popover=auto] #orders-sound-toggle")
    assert has_element?(lv, "#staff-profile-menu #header-push-toggle")
    assert has_element?(lv, "#staff-profile-menu a[href='/staff/auth/log_out']")
    assert has_element?(lv, "#staff-profile-menu #app-version")
    assert has_element?(lv, "#new-orders-notifier[hidden][data-count='0']")
    refute has_element?(lv, "#header-new-orders")

    assert has_element?(
             lv,
             "#staff-alert-tracker[hidden][data-branch-id='#{branch.id}'][data-overdue-ids=''][data-kitchen-late-ids=''][data-channel-cancelled-ids='']"
           )
  end

  test "branch editor renders upper routes alongside its internal navigation", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch}/edit")

    refute has_element?(
             view,
             "#staff-context-navigation .staff-header-route-tabs:not(.staff-header-inner-tabs)"
           )

    assert has_element?(view, ".staff-header-title-wrap .staff-header-title-picker > summary")

    assert has_element?(
             view,
             ".staff-header-title-wrap .staff-header-title-option[aria-current='page']"
           )

    assert has_element?(view, "#branch-content-navigation")

    assert has_element?(
             view,
             "#branch-content-navigation #content-nav-branch-overview[aria-current='page'][href='/staff/branches/#{branch.slug}/edit']"
           )

    refute has_element?(view, "#staff-header #command-palette-trigger")
  end

  test "limited staff keeps profile controls without order sound or settings", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products")
    refute has_element?(lv, "#new-orders-notifier")
    refute has_element?(lv, "#header-new-orders")
    refute has_element?(lv, "#nav-section-settings")
    refute has_element?(lv, "#staff-profile-menu #orders-sound-toggle")
    assert has_element?(lv, "#staff-profile-menu #header-push-toggle")

    assert has_element?(
             lv,
             "#sidebar-group-menu[open] #sidebar-product-section-tab-products[aria-current='page']"
           )

    refute has_element?(lv, "#sidebar-group-menu #sidebar-product-section-tab-categories")
  end

  test "product editor uses the shared back link and shell navigation without breadcrumbs", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/products/new?search=milk")

    assert has_element?(view, "#staff-header #staff-header-page-title")
    assert has_element?(view, "#staff-header-page-title", "Create product")
    refute has_element?(view, "#staff-page-header h1")

    assert has_element?(
             view,
             "#staff-header .staff-header-back[href*='/products'][href*='search=milk']"
           )

    assert has_element?(view, "#staff-header-page-actions button[form='product-form']")
    assert has_element?(view, "#staff-header #staff-context-navigation")
    refute has_element?(view, "[data-slot='breadcrumb']")
    refute has_element?(view, ".staff-shell-content #staff-context-navigation")
  end

  test "gallery demonstrates compact and custom title slots", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/foundation-gallery?view=forms")

    assert has_element?(view, "#staff-header-sidebar-controls #gallery-header-compact-action")
    assert has_element?(view, "#staff-header-page-title span[aria-hidden='true']", "Fixture")
    assert has_element?(view, "#staff-header #staff-context-navigation")
  end

  test "product list and stop list use their exact menu labels in the shared title", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    for {path, title} <- [{"", "Products"}, {"/stops", "Stop list"}] do
      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/products" <> path)
      assert has_element?(view, "#staff-header-page-title .staff-title-page", title)
      assert has_element?(view, "#staff-header-page-title .staff-title-group", "Menu")
    end
  end

  test "courier navigation follows the branch capability", %{conn: conn} do
    branch = insert(:branch)

    staff =
      insert(:staff,
        role: insert(:role, permissions: ["orders.read", "orders.deliver", "orders.update"])
      )

    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, off, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")
    refute has_element?(off, "#sidebar-section-nav-deliveries")
    refute has_element?(off, "#sidebar-section-nav-couriers")
    GenServer.stop(off.pid)

    {:ok, _} = Features.configure("couriers", :franchise, true, actor: "host")
    {:ok, _} = Features.configure("couriers", {:branch, branch.id}, true, actor: "host")
    {:ok, on, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")
    assert has_element?(on, "#sidebar-section-nav-deliveries")
    assert has_element?(on, "#sidebar-section-nav-couriers")
  end

  test "analytics group is expandable away from reports and links to statistics", %{
    conn: conn
  } do
    branch = insert(:branch)

    staff =
      insert(:staff, role: insert(:role, permissions: ["statistics.read", "statistics.network"]))

    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")
    assert has_element?(view, "#sidebar-group-analytics:not([open])")
    assert has_element?(view, "#sidebar-group-analytics-toggle")

    assert has_element?(view, "#sidebar-section-nav-statistics")
  end

  test "active product and settings sections expand in the main sidebar with unique links", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, products, _} = live(conn, ~p"/staff/b/#{branch}/products/tags")

    assert has_element?(
             products,
             "#sidebar-group-menu[open] #sidebar-product-section-tab-tags[aria-current='page']"
           )

    assert has_element?(
             products,
             "#nav-section-main [data-sidebar=menu] > li > #sidebar-group-menu > summary#sidebar-group-menu-toggle"
           )

    assert has_element?(
             products,
             "#sidebar-group-menu ul > li > #sidebar-product-section-tab-tags"
           )

    refute has_element?(products, "#sidebar-group-menu > a[data-sidebar=menu-button]")

    assert has_element?(
             products,
             "#staff-context-navigation #product-section-tab-tags[aria-current='page']"
           )

    assert has_element?(
             products,
             "#sidebar-group-menu #sidebar-product-section-tab-products[href='/staff/b/#{branch.slug}/products']"
           )

    for path <- [
          ~p"/staff/branches/#{branch.slug}/edit",
          ~p"/staff/branches/#{branch.slug}/edit/hours"
        ] do
      {:ok, settings, _} = live(conn, path)

      assert has_element?(
               settings,
               "#sidebar-group-settings[open] #sidebar-settings-nav-branches[aria-current='page']"
             )

      assert has_element?(
               settings,
               "#nav-section-settings > li > #sidebar-group-settings > summary#sidebar-group-settings-toggle"
             )

      assert has_element?(
               settings,
               "#sidebar-group-settings > ul > li > #sidebar-settings-nav-branches"
             )

      assert has_element?(
               settings,
               "#staff-title-picker #settings-nav-branches[aria-current='page']"
             )

      refute has_element?(settings, "#sidebar-settings-nav-branch_settings")
      refute has_element?(settings, "#settings-nav-branch_settings")
      refute has_element?(settings, "#sidebar-staff-section-navigation")
    end

    {:ok, orders, _} = live(conn, ~p"/staff/b/#{branch}/orders")

    assert has_element?(
             orders,
             "#sidebar-group-orders[open] #sidebar-section-nav-orders[aria-current='page']"
           )

    assert has_element?(
             orders,
             "#staff-context-navigation #section-nav-orders[aria-current='page']"
           )

    assert has_element?(
             orders,
             "main #orders-page > #orders-filters #order-status-tabs #order-status-tab-all[aria-current='page']"
           )

    refute has_element?(orders, "#main-sidebar #sidebar-order-status-tabs")
    refute has_element?(orders, "#staff-context-navigation #order-status-tabs")

    {:ok, logs, _} = live(conn, ~p"/staff/logs")

    assert has_element?(
             logs,
             "#sidebar-group-settings[open] #sidebar-settings-nav-system[aria-current='page']"
           )

    assert has_element?(
             logs,
             "#staff-context-navigation #data-system-navigation #data-system-action-events[aria-current='page']"
           )
  end

  test "settings title moves to the fixed header while actions remain in page content", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, lv, _} = live(conn, ~p"/staff/branches")
    assert has_element?(lv, "#staff-header h1 .staff-title-page", "Branches")
    assert has_element?(lv, "#staff-header h1 .staff-title-group", "Settings")
    assert has_element?(lv, "main #branches-toolbar .staff-page-toolbar-actions #create-branch")
    refute has_element?(lv, "main h1")
  end

  test "header switcher retains the working branch across network pages", %{conn: conn} do
    assert {:ok, _} = Features.configure("analytics_franchise", :franchise, true, actor: "host")
    center = insert(:branch, name: "Center")
    north = insert(:branch, name: "North")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: center)
    insert(:staff_branch, staff: staff, branch: north)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => center.id})

    {:ok, global, _} = live(conn, ~p"/staff/settings")
    assert has_element?(global, "#staff-header #header-branch summary[aria-label='Center']")
    assert has_element?(global, "#header-branch summary .staff-branch-mark")

    assert has_element?(
             global,
             "#header-branch summary .staff-franchise-name",
             Delivest.Franchise.get_settings().name
           )

    assert has_element?(global, "#header-branch summary .staff-branch-name", "Center")
    assert has_element?(global, "#header-branch-menu a[data-branch-option='Center']")
    assert has_element?(global, "#header-branch-menu a[data-branch-option='North']")
    refute has_element?(global, "#header-branch-menu a:not([data-branch-option])")
    refute has_element?(global, "#header-branch-menu #header-branch-picker")
    refute has_element?(global, "#header-branch-menu #branch-picker-home")

    {:ok, network, _} = live(conn, ~p"/staff/network")
    assert has_element?(network, "#header-branch summary[aria-label='Center']")
    refute has_element?(network, "#header-network-scope")
    assert has_element?(network, "#network-compare-button")
    refute has_element?(network, "#network-overview-tabs")
    assert has_element?(network, "#nav-section-main a[href='/staff/b/#{center.slug}/products']")
    refute has_element?(network, "#nav-section-main a[href='/staff/b/#{north.slug}/products']")

    {:ok, edit, _} = live(conn, ~p"/staff/branches/#{north.slug}/edit")
    assert has_element?(edit, "#staff-header #header-branch summary[aria-label='North']")

    {:ok, delivery, _} = live(conn, ~p"/staff/b/#{center}/delivery/address")
    assert has_element?(delivery, "#staff-header #header-branch summary[aria-label='Center']")

    {:ok, dadata, _} = live(conn, ~p"/staff/b/#{center}/integrations/dadata")
    assert has_element?(dadata, "#staff-header #header-branch summary[aria-label='Center']")

    {:ok, scoped, _} = live(conn, ~p"/staff/b/#{center}/dashboard")
    assert has_element?(scoped, "#staff-header #header-branch summary[aria-label='Center']")
    assert has_element?(scoped, "#header-branch summary .staff-branch-name", "Center")
  end

  test "settings pages share one sidebar and keep their page content", %{conn: conn} do
    branch = insert(:branch, slug: "settings-nav-branch")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    pages = [
      {"/staff/settings/features?branch=#{branch.slug}", "system", "#settings-features"},
      {"/staff/franchise/brand", "franchise", "#franchise-settings-form"},
      {"/staff/branches/#{branch.slug}/edit", "branches", "#branch-section-hours"},
      {"/staff/branches/#{branch.slug}/edit/hours", "branches", "#branch-form"},
      {"/staff/b/#{branch.slug}/integrations", "branches", "#integration-frontpad"},
      {"/staff/b/#{branch.slug}/delivery", "branches", "#delivery-couriers-card"}
    ]

    navigation =
      Enum.map(pages, fn {path, active_id, content} ->
        {:ok, view, _} = live(conn, path)

        nav_selector =
          if has_element?(view, ".staff-header-title-picker") do
            refute has_element?(view, "#staff-context-navigation > #settings-navigation")
            ".staff-header-title-menu"
          else
            assert has_element?(view, "#staff-context-navigation > #settings-navigation")
            "#settings-navigation"
          end

        assert has_element?(view, "#settings-center > .min-w-0 #{content}")

        if active_id,
          do: assert(has_element?(view, "#settings-nav-#{active_id}[aria-current='page']")),
          else: refute(has_element?(view, "#settings-nav-features"))

        refute has_element?(view, "#staff-section-navigation")

        document = LazyHTML.from_fragment(render(view))
        assert Enum.count(LazyHTML.query(document, nav_selector)) == 1

        ids = document |> LazyHTML.query("#{nav_selector} a") |> LazyHTML.attribute("id")
        hrefs = document |> LazyHTML.query("#{nav_selector} a") |> LazyHTML.attribute("href")
        {path, ids, hrefs}
      end)

    assert navigation |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> length() == 1
    direct_hrefs = navigation |> hd() |> elem(2)
    assert Enum.member?(direct_hrefs, "/staff/branches")
    refute Enum.member?(direct_hrefs, "/staff/branches/#{branch.slug}/edit")

    for {path, _ids, hrefs} <- navigation do
      if path == "/staff/franchise/brand" do
        assert Enum.member?(hrefs, "/staff/branches")
      else
        assert hrefs == direct_hrefs
      end
    end
  end

  test "settings navigation never uses an inaccessible branch", %{conn: conn} do
    allowed = insert(:branch, slug: "allowed-settings")
    denied = insert(:branch, slug: "denied-settings")

    staff =
      insert(:staff, role: insert(:role, permissions: ["franchise.update", "branches.read"]))

    insert(:staff_branch, staff: staff, branch: allowed)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => denied.id})

    for path <- ["/staff/settings", "/staff/franchise/brand"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#staff-context-navigation > #settings-navigation")

      assert has_element?(view, "#settings-nav-branches[href='/staff/branches']")
      refute has_element?(view, "#settings-nav-branch_settings")

      refute has_element?(view, "#settings-navigation a[href*='#{denied.slug}']")
      refute has_element?(view, "#settings-nav-integrations")
    end
  end

  test "network overview does not show a saved branch order notifier", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, network, _} = live(conn, ~p"/staff/network")
    assert has_element?(network, "#staff-header-page-title", "Network overview")
    assert has_element?(network, "#statistics-sales-detail")
    refute has_element?(network, "#new-orders-notifier")
    {:ok, scoped, _} = live(conn, ~p"/staff/b/#{branch}/dashboard")
    assert has_element?(scoped, "#new-orders-notifier[hidden][data-count='0']")
    refute has_element?(scoped, "#header-new-orders")
  end
end
