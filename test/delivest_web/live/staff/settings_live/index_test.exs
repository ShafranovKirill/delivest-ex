defmodule DelivestWeb.Staff.SettingsLive.IndexTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  alias Delivest.Features
  alias Delivest.Features.Settings
  alias Delivest.Identity.Branch.BranchInfo

  test "disabled optional section disappears from navigation and rejects its direct URL", %{
    conn: conn
  } do
    branch = insert(:branch)

    assert {:ok, _} =
             Features.configure("kitchen", {:branch, branch.id}, false, actor: "test")

    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, orders, _} = live(conn, ~p"/staff/b/#{branch}/orders")
    refute has_element?(orders, "#main-sidebar a[href='/staff/b/#{branch.slug}/kitchen']")

    refute has_element?(
             orders,
             "#staff-context-navigation a[href='/staff/b/#{branch.slug}/kitchen']"
           )

    assert {:error, {:redirect, %{to: "/staff/dashboard"}}} =
             live(conn, ~p"/staff/b/#{branch}/kitchen")

    {:ok, settings, _} = live(conn, ~p"/staff/settings/features")
    assert has_element?(settings, "#feature-toggle-kitchen")
  end

  test "toggling an add-on refreshes open core navigation without leaving the order page", %{
    conn: conn
  } do
    branch = insert(:branch)
    Delivest.Repo.insert!(%BranchInfo{branch_id: branch.id, kitchen: %{enabled: true}})
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, orders, _} = live(conn, ~p"/staff/b/#{branch}/orders")
    assert has_element?(orders, "a[href='/staff/b/#{branch.slug}/kitchen']")
    initial_revision = sidebar_revision(orders)

    {:ok, preview} = Features.disable_preview("kitchen", {:branch, branch.id})
    assert {:ok, _} = Settings.configure(staff, "kitchen", {:branch, branch.id}, false, preview)
    refute Features.enabled?("kitchen", {:branch, branch.id})

    refute inspect(DelivestWeb.StaffNav.entries(staff, branch)) =~
             "/staff/b/#{branch.slug}/kitchen"

    assert sidebar_revision(orders) > initial_revision
    refute has_element?(orders, "#main-sidebar a[href='/staff/b/#{branch.slug}/kitchen']")
    assert has_element?(orders, "#nav-section-main")
  end

  defp sidebar_revision(view) do
    [revision] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#main-sidebar")
      |> LazyHTML.attribute("data-capability-revision")

    String.to_integer(revision)
  end

  defp login(conn, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    init_test_session(conn, %{"staff_id" => staff.id})
  end

  test "settings begins with scope and links to the existing editors", %{conn: conn} do
    branch = insert(:branch)
    conn = login(conn, ["admin"])
    {:ok, home, _} = live(conn, ~p"/staff/settings")
    assert has_element?(home, "#settings-home-branches[href='/staff/branches']")
    assert has_element?(home, "#settings-home-franchise[href='/staff/franchise']")

    assert has_element?(
             home,
             "#settings-home-system[href='/staff/settings/system?branch=#{branch.slug}']"
           )

    refute has_element?(home, "#settings-features")

    {:ok, scoped, _} = live(conn, ~p"/staff/settings?#{%{branch: branch.slug}}")

    assert has_element?(
             scoped,
             "#settings-home-branch_settings[href='/staff/branches/#{branch.slug}/edit']",
             branch.name
           )

    {:ok, system, _} = live(conn, ~p"/staff/settings/system?#{%{branch: branch.slug}}")

    assert has_element?(
             system,
             "#settings-home-features[href='/staff/settings/features?branch=#{branch.slug}']"
           )

    assert has_element?(
             system,
             "#settings-home-instance_backup[href='/staff/franchise/snapshot']"
           )
  end

  test "integration permission changes are network-wide even on a branch page", %{conn: conn} do
    branch = insert(:branch)
    {:ok, lv, _} = live(login(conn, ["admin"]), "/staff/settings/features?branch=#{branch.slug}")

    network_path = "/staff/settings/features?feature=integration_yandex_ads"
    assert has_element?(lv, "#feature-network-integration_yandex_ads[href='#{network_path}']")
    refute has_element?(lv, "#feature-toggle-integration_yandex_ads")
    render_click(lv, "toggle", %{"feature" => "integration_yandex_ads"})
    assert Delivest.Integrations.StaffAccess.allowed?(:yandex_ads)
    {:ok, lv, _} = live(login(conn, ["admin"]), network_path)
    refute has_element?(lv, "#feature-segments")
    render_click(element(lv, "#feature-toggle-integration_yandex_ads"))
    assert has_element?(lv, "#feature-confirmation", "Scope: network")

    assert has_element?(
             lv,
             "#feature-confirmation",
             "Existing connection activity will continue."
           )

    render_click(element(lv, "#feature-confirmation [data-dialog-confirm]"))

    assert has_element?(lv, "#feature-toggle-integration_yandex_ads[aria-checked=false]")

    refute has_element?(
             lv,
             "#feature-integration_yandex_ads a[href='/staff/integrations/yandex-ads']"
           )

    refute Delivest.Integrations.StaffAccess.allowed?(:yandex_ads)
  end

  test "branches.read alone exposes the branch registry without unrelated settings", %{conn: conn} do
    {:ok, lv, _} = live(login(conn, ["branches.read"]), ~p"/staff/settings")
    assert has_element?(lv, "#settings-nav-branches")
    refute has_element?(lv, "#feature-segments")
    refute has_element?(lv, "#settings-nav-franchise")
    refute has_element?(lv, "#settings-nav-integrations")
  end

  test "delivery.read alone keeps the branch registry reachable", %{conn: conn} do
    {:ok, lv, _} = live(login(conn, ["delivery.read"]), ~p"/staff/settings")
    assert has_element?(lv, "#settings-nav-branches[href='/staff/branches']")
    refute has_element?(lv, "#settings-nav-franchise")
    refute has_element?(lv, "#settings-nav-integrations")
  end

  test "integrations.read alone exposes the integrations navigation", %{conn: conn} do
    {:ok, lv, _} = live(login(conn, ["integrations.read"]), ~p"/staff/settings")
    assert has_element?(lv, "#settings-home-branches")
    assert has_element?(lv, "#settings-home-integrations[href='/staff/integrations']")
    refute has_element?(lv, "#settings-connections")
    refute has_element?(lv, "#feature-integration_yandex_ads")
    refute has_element?(lv, "#settings-nav-franchise")
    assert has_element?(lv, "#settings-nav-branches")
  end

  test "obsolete status filter does not hide features", %{conn: conn} do
    {:ok, lv, _} = live(login(conn, ["admin"]), "/staff/settings/features?filter=disabled")

    assert has_element?(lv, "#feature-couriers")
    assert has_element?(lv, "#feature-analytics_funnel")
    refute has_element?(lv, "#settings-feature-filter")
  end

  test "URL branch beats saved preference for scope and sidebar destinations", %{conn: conn} do
    saved = insert(:branch)
    selected = insert(:branch)

    staff =
      insert(:staff,
        role: insert(:role, permissions: ["admin"]),
        last_selected_branch_id: saved.id
      )

    conn =
      init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => saved.id})

    {:ok, scoped, _} = live(conn, "/staff/settings/features?branch=#{selected.slug}")
    refute has_element?(scoped, "#settings-scope")

    assert has_element?(
             scoped,
             "#settings-nav-system[href='/staff/settings/system?branch=#{selected.slug}']"
           )

    assert has_element?(
             scoped,
             "#sidebar-settings-nav-system[href='/staff/settings/system?branch=#{selected.slug}']"
           )

    refute has_element?(scoped, "#header-branch-all")

    assert has_element?(
             scoped,
             "#feature-couriers a[href='/staff/b/#{selected.slug}/delivery/couriers']"
           )

    assert has_element?(
             scoped,
             "#feature-analytics_links a[href*='feature=analytics_links']",
             "Availability and dependencies"
           )

    assert has_element?(scoped, "#header-branch summary[aria-label='#{selected.name}']")
    assert has_element?(scoped, "#nav-section-main a[href='/staff/b/#{selected.slug}/dashboard']")
    assert has_element?(scoped, "#nav-section-main a[href='/staff/b/#{selected.slug}/orders']")

    {:ok, network_settings, _} = live(conn, ~p"/staff/settings")

    assert has_element?(
             network_settings,
             "#settings-nav-system[href='/staff/settings/system?branch=#{saved.slug}']"
           )

    assert has_element?(
             network_settings,
             "#sidebar-settings-nav-system[href='/staff/settings/system?branch=#{saved.slug}']"
           )

    assert has_element?(
             network_settings,
             "#header-branch-#{selected.id}[href^='/staff/branches/select/#{selected.id}?'][href*='from=%2Fstaff%2Fsettings']"
           )

    expected_branch_path = "/staff/settings/features?branch=#{selected.slug}"

    assert {:ok, %{path: ^expected_branch_path}} =
             DelivestWeb.StaffBranchPath.transition(
               "/staff/settings/features",
               {:branch, selected.slug}
             )

    assert {:ok, %{path: "/staff/settings/features"}} =
             DelivestWeb.StaffBranchPath.transition(
               "/staff/settings/features?branch=#{selected.slug}",
               :network
             )

    {:ok, network, _} = live(conn, ~p"/staff/franchise/brand")
    assert has_element?(network, "#header-branch summary[aria-label='#{saved.name}']")
    assert has_element?(network, "#nav-section-main a[href='/staff/b/#{saved.slug}/dashboard']")

    assert has_element?(
             network,
             "#nav-section-main a[href='/staff/b/#{saved.slug}/orders']"
           )
  end

  test "inaccessible branch query exits to the network summary", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/staff/settings", flash: flash}}} =
             live(login(conn, ["admin"]), "/staff/settings?branch=missing-branch")

    assert flash["error"] == "Permission denied"
  end
end
