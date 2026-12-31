defmodule DelivestWeb.Staff.BranchInUrlTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Repo
  alias DelivestWeb.StaffBranchPath

  setup %{conn: conn} do
    own = insert(:branch, name: "Own")
    second = insert(:branch, name: "Second")
    foreign = insert(:branch, name: "Foreign")
    staff = insert(:staff, role: insert(:role, permissions: ["orders.read", "products.read"]))
    insert(:staff_branch, staff: staff, branch: own)
    insert(:staff_branch, staff: staff, branch: second)

    %{
      conn: init_test_session(conn, %{"staff_id" => staff.id}),
      staff: staff,
      own: own,
      second: second,
      foreign: foreign
    }
  end

  test "a foreign or unknown branch in the address is not opened", ctx do
    assert {:error, {:redirect, %{to: "/staff/branches/select", flash: %{"error" => _}}}} =
             live(ctx.conn, ~p"/staff/b/#{ctx.foreign}/orders")

    assert {:error, {:redirect, %{to: "/staff/branches/select"}}} =
             live(ctx.conn, "/staff/b/no-such-branch/orders")
  end

  test "an open branch closes when a role loses admin but retains the page permission", ctx do
    role = insert(:role, permissions: ["admin", "products.read"])
    staff = insert(:staff, role: role)
    conn = init_test_session(ctx.conn, %{"staff_id" => staff.id})

    {:ok, view, _} = live(conn, ~p"/staff/b/#{ctx.foreign}/products")
    assert has_element?(view, "#staff-header")

    role |> Ecto.Changeset.change(permissions: ["products.read"]) |> Repo.update!()
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :role_updated)

    assert_redirect(view, ~p"/staff/branches/select")
  end

  test "the sidebar switches between accessible branches in place", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.own}/products")

    assert has_element?(lv, "#staff-header #header-branch-#{ctx.own.id}.staff-menu-active")

    assert has_element?(
             lv,
             ~s(#header-branch-#{ctx.second.id}[href^="/staff/branches/select/#{ctx.second.id}?"][href*="from="])
           )

    refute has_element?(lv, "#header-branch-#{ctx.foreign.id}")
  end

  test "two tabs with different branches do not affect each other", ctx do
    {:ok, own_tab, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.own}/orders")
    {:ok, second_tab, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.second}/orders")

    conn = get(ctx.conn, ~p"/staff/branches/select/#{ctx.second.id}")
    assert redirected_to(conn) == ~p"/staff/b/#{ctx.second}/orders"

    assert render(own_tab) =~ "Own"
    assert render(second_tab) =~ "Second"
    assert has_element?(own_tab, ~s(#main-sidebar a[href="/staff/b/#{ctx.own.slug}/products"]))
  end

  test "the switcher keeps the section and remembers the branch", ctx do
    conn = get(ctx.conn, ~p"/staff/branches/select/#{ctx.second.id}?to=/products/stops")
    assert redirected_to(conn) == ~p"/staff/b/#{ctx.second}/products/stops"
    assert get_session(conn, :active_branch_id) == ctx.second.id

    conn = conn |> recycle() |> get(~p"/staff")
    assert redirected_to(conn) == ~p"/staff/b/#{ctx.second}/orders"

    conn = get(ctx.conn, ~p"/staff/branches/select/#{ctx.own.id}?to=//evil.example")
    assert redirected_to(conn) == ~p"/staff/branches/select"

    conn = get(ctx.conn, ~p"/staff/branches/select/#{ctx.foreign.id}")
    assert redirected_to(conn) == ~p"/staff/branches/select"
  end

  test "the home page falls back to the first accessible branch", ctx do
    conn =
      ctx.conn
      |> init_test_session(%{"staff_id" => ctx.staff.id, "active_branch_id" => ctx.foreign.id})
      |> get(~p"/staff")

    assert redirected_to(conn) == ~p"/staff/b/#{ctx.own}/orders"
  end

  test "explicit network access retains the working branch", ctx do
    grant_franchise_read(ctx.staff)

    conn =
      init_test_session(ctx.conn, %{"staff_id" => ctx.staff.id, "active_branch_id" => ctx.own.id})

    expected = "/staff/b/#{ctx.own.slug}/dashboard"

    assert {:error, {:redirect, %{to: ^expected}}} =
             live(conn, ~p"/staff/dashboard")

    conn = get(conn, ~p"/staff/branches/all")
    assert redirected_to(conn) == ~p"/staff/network"
    assert get_session(conn, :active_branch_id) == ctx.own.id
    assert redirected_to(conn |> recycle() |> get(~p"/staff")) == ~p"/staff/b/#{ctx.own}/orders"
  end

  test "an open card leads to the list of the section in another branch" do
    id = Ecto.UUID.generate()

    assert StaffBranchPath.section("/staff/b/own/orders/#{id}/edit") == "/orders"
    assert StaffBranchPath.section("/staff/b/own/products/stops") == "/products/stops"
    assert StaffBranchPath.section("/staff/b/own/products/tags/#{id}/edit") == "/products/tags"
    assert StaffBranchPath.section("/staff/clients") == nil
    refute StaffBranchPath.valid_section?("//evil.example")
  end

  test "scope policy keeps only compatible list filters and drops object identity", ctx do
    {:ok, %{path: path}} =
      StaffBranchPath.transition(
        "/staff/b/#{ctx.own.slug}/products?search=pizza&page=3&category_id=old&is_active=true",
        {:branch, ctx.second.slug}
      )

    assert path == "/staff/b/#{ctx.second.slug}/products?is_active=true&search=pizza" or
             path == "/staff/b/#{ctx.second.slug}/products?search=pizza&is_active=true"

    order_id = Ecto.UUID.generate()

    assert {:ok, %{path: orders_path}} =
             StaffBranchPath.transition(
               "/staff/b/#{ctx.own.slug}/orders/#{order_id}",
               {:branch, ctx.second.slug}
             )

    assert orders_path == "/staff/b/#{ctx.second.slug}/orders"

    assert {:ok, %{path: hours_path}} =
             StaffBranchPath.transition(
               "/staff/branches/#{ctx.own.slug}/edit/hours",
               {:branch, ctx.second.slug}
             )

    assert hours_path == "/staff/branches/#{ctx.second.slug}/edit/hours"
  end

  test "network counterparts and explicit fallback do not silently change sections", ctx do
    assert {:ok, %{path: "/staff/network/sales?period=today"}} =
             StaffBranchPath.transition(
               "/staff/b/#{ctx.own.slug}/statistics?period=today&link_id=old",
               :network
             )

    assert {:ok, %{path: integrations_path}} =
             StaffBranchPath.transition("/staff/integrations", {:branch, ctx.second.slug})

    assert integrations_path == "/staff/b/#{ctx.second.slug}/integrations"

    assert {:fallback, %{path: overview_path}} =
             StaffBranchPath.transition("/staff/franchise/brand", {:branch, ctx.second.slug})

    assert overview_path == "/staff/b/#{ctx.second.slug}/dashboard"

    assert {:choice, %{stay: stay_path, overview: "/staff/network"}} =
             StaffBranchPath.transition("/staff/b/#{ctx.own.slug}/products", :network)

    assert stay_path == "/staff/b/#{ctx.own.slug}/products"

    assert :error == StaffBranchPath.transition("https://evil.example/staff/dashboard", :network)
    assert :error == StaffBranchPath.transition("/staff/b/#{ctx.own.slug}/invented", :network)
    refute StaffBranchPath.valid_section?("/invented")
  end

  test "settings summary changes only URL scope and discards obsolete filters", ctx do
    grant_franchise_read(ctx.staff)
    source = "/staff/settings?branch=#{ctx.own.slug}&filter=attention&page=3&selected=old"

    assert {:ok, %{path: branch_path}} =
             StaffBranchPath.transition(source, {:branch, ctx.second.slug})

    assert branch_path == "/staff/settings?branch=#{ctx.second.slug}"

    assert {:ok, %{path: network_path}} = StaffBranchPath.transition(source, :network)
    assert network_path == "/staff/settings"

    assert {:ok, %{path: "/staff/settings"}} =
             StaffBranchPath.transition(
               "/staff/settings?filter=unknown&branch=#{ctx.own.slug}",
               :network
             )

    conn =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <> URI.encode_query(%{"from" => source})
      )

    assert redirected_to(conn) == branch_path

    conn = get(ctx.conn, "/staff/branches/all?" <> URI.encode_query(%{"from" => source}))
    assert redirected_to(conn) == network_path
  end

  test "shared integration routes keep network scope when selecting a point", ctx do
    for provider <- ~w(dadata zvonok yookassa) do
      network_path = "/staff/integrations/#{provider}"

      assert {:ok, %{path: ^network_path}} =
               StaffBranchPath.transition(
                 "/staff/b/#{ctx.own.slug}/integrations/#{provider}",
                 {:branch, ctx.second.slug}
               )

      assert {:ok, %{path: ^network_path}} =
               StaffBranchPath.transition(network_path, {:branch, ctx.second.slug})
    end
  end

  test "client switch preserves the shared card and allowed list filters", ctx do
    client = insert(:client)

    for path <- [
          "/staff/clients?search=Shared&filters%5B0%5D%5Bfield%5D=status&filters%5B0%5D%5Bop%5D=%3D%3D&filters%5B0%5D%5Bvalue%5D=active&order_by%5B%5D=name&order_by%5B%5D=id",
          "/staff/clients/#{client.id}?search=Shared&page=2&orders_page=3",
          "/staff/clients/#{client.id}/edit?search=Shared&page=2"
        ] do
      assert {:ok, %{path: switched, label: nil}} =
               StaffBranchPath.transition(path, {:branch, ctx.second.slug})

      assert URI.parse(switched).path == URI.parse(path).path

      assert Enum.to_list(URI.query_decoder(URI.parse(switched).query)) ==
               Enum.to_list(URI.query_decoder(URI.parse(path).query))
    end

    assert {:ok, %{path: "/staff/clients?search=Shared"}} =
             StaffBranchPath.transition(
               "/staff/clients?search=Shared&branch=foreign&unexpected=1",
               {:branch, ctx.second.slug}
             )
  end

  test "Yandex Eda keeps branch restaurants separate from shared credentials", ctx do
    restaurant = "/staff/b/#{ctx.own.slug}/integrations/yandex-eda"
    next_restaurant = "/staff/b/#{ctx.second.slug}/integrations/yandex-eda"
    shared = "/staff/integrations/yandex-eda"

    assert {:ok, %{path: ^next_restaurant}} =
             StaffBranchPath.transition(restaurant, {:branch, ctx.second.slug})

    assert {:ok, %{path: ^shared}} =
             StaffBranchPath.transition(shared, {:branch, ctx.second.slug})
  end

  test "controller requires an explicit overview choice and rejects arbitrary destinations",
       ctx do
    grant_franchise_read(ctx.staff)
    source = "/staff/branches/#{ctx.own.slug}/edit/hours"

    conn =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <> URI.encode_query(%{"from" => source})
      )

    assert redirected_to(conn) == "/staff/branches/#{ctx.second.slug}/edit/hours"

    from = "/staff/b/#{ctx.own.slug}/products"
    conn = get(ctx.conn, "/staff/branches/all?" <> URI.encode_query(%{"from" => from}))
    assert redirected_to(conn) == from

    conn =
      get(
        ctx.conn,
        "/staff/branches/all?" <> URI.encode_query(%{"from" => from, "fallback" => "overview"})
      )

    assert redirected_to(conn) == "/staff/network"

    network_from = "/staff/franchise/brand"

    conn =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <> URI.encode_query(%{"from" => network_from})
      )

    assert redirected_to(conn) == network_from

    conn =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <>
          URI.encode_query(%{"from" => network_from, "fallback" => "overview"})
      )

    assert redirected_to(conn) == "/staff/b/#{ctx.second.slug}/dashboard"

    conn = get(ctx.conn, "/staff/branches/select/#{ctx.second.id}?to=%2Ftotally-fake")
    assert redirected_to(conn) == "/staff/branches/select"

    conn =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <>
          URI.encode_query(%{"from" => "/staff/b/#{ctx.own.slug}/products?search=%"})
      )

    assert redirected_to(conn) == "/staff/branches/select"
  end

  test "network navigation retains the saved branch sidebar destinations", ctx do
    grant_franchise_read(ctx.staff)
    selected = get(ctx.conn, "/staff/branches/select/#{ctx.own.id}")
    assert redirected_to(selected) == "/staff/b/#{ctx.own.slug}/orders"

    conn = init_test_session(recycle(ctx.conn), %{"staff_id" => ctx.staff.id})

    {:ok, network, _} = live(conn, ~p"/staff/network")
    assert has_element?(network, "#sidebar-overview-network[data-active='true']")

    assert has_element?(network, "#nav-section-main a[href='/staff/b/#{ctx.own.slug}/products']")

    refute has_element?(
             network,
             "#nav-section-main a[href='/staff/b/#{ctx.second.slug}/products']"
           )

    {:ok, scoped, _} = live(conn, ~p"/staff/b/#{ctx.own}/products")
    assert has_element?(scoped, "#nav-section-main a[href='/staff/b/#{ctx.own.slug}/products']")
  end

  test "explicit selection keeps a nonfirst working branch across global pages", ctx do
    role = Repo.get!(Delivest.Identity.Role, ctx.staff.role_id)
    role |> Ecto.Changeset.change(permissions: ["admin"]) |> Repo.update!()
    Cachex.del(:staff_cache, ctx.staff.id)
    own_product = insert_branch_product(ctx.own.id, name: "Own soup", price: 1_000)
    second_product = insert_branch_product(ctx.second.id, name: "Second soup", price: 2_000)

    for {branch, product} <- [{ctx.own, own_product}, {ctx.second, second_product}] do
      branch.id
      |> order_fixture(product: product)
      |> Ecto.Changeset.change(status: :completed)
      |> Repo.update!()
    end

    selected = get(ctx.conn, "/staff/branches/select/#{ctx.second.id}")
    assert redirected_to(selected) == "/staff/b/#{ctx.second.slug}/dashboard"

    assert Repo.get!(Delivest.Identity.Staff, ctx.staff.id).last_selected_branch_id ==
             ctx.second.id

    conn = init_test_session(recycle(ctx.conn), %{"staff_id" => ctx.staff.id})

    for path <- ["/staff/roles", "/staff/settings", "/staff/network"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#header-branch summary[aria-label='Second']")

      assert has_element?(
               view,
               "#nav-section-main a[href='/staff/b/#{ctx.second.slug}/products']"
             )

      refute has_element?(view, "#nav-section-main a[href='/staff/b/#{ctx.own.slug}/products']")

      view |> form("#command-palette-form", %{query: "Products"}) |> render_change()

      assert has_element?(
               view,
               "#command-source-page-products[href='/staff/b/#{ctx.second.slug}/products']"
             )

      view |> form("#command-palette-form", %{query: "Sales"}) |> render_change()

      assert has_element?(
               view,
               "#command-source-page-statistics[href='/staff/b/#{ctx.second.slug}/statistics']"
             )
    end

    {:ok, products, _} = live(conn, "/staff/b/#{ctx.second.slug}/products")
    assert has_element?(products, "#product-row-#{second_product.id}")
    refute has_element?(products, "#product-row-#{own_product.id}")

    {:ok, network, _} = live(conn, "/staff/network?period=today")
    assert :sys.get_state(network.pid).socket.assigns.overview.summary.revenue == 3_000
    assert has_element?(network, "#header-branch summary[aria-label='Second']")

    {:ok, explicit, _} = live(conn, "/staff/b/#{ctx.own.slug}/products")
    assert has_element?(explicit, "#product-row-#{own_product.id}")

    assert Repo.get!(Delivest.Identity.Staff, ctx.staff.id).last_selected_branch_id ==
             ctx.second.id
  end

  defp grant_franchise_read(staff) do
    role = Repo.get!(Delivest.Identity.Role, staff.role_id)

    role
    |> Ecto.Changeset.change(permissions: role.permissions ++ ["franchise.read"])
    |> Repo.update!()

    Cachex.del(:staff_cache, staff.id)
  end

  test "chooser targets and return paths are allowlisted", ctx do
    target = "/staff/branches/#{ctx.own.slug}/edit/hours"

    assert {:ok, %{source: ^target, return_to: "/staff/franchise/brand"}} =
             StaffBranchPath.selection_intent(target, "/staff/franchise/brand")

    assert {:ok, %{path: selected_path}} =
             StaffBranchPath.transition(target, {:branch, ctx.second.slug})

    assert selected_path == "/staff/branches/#{ctx.second.slug}/edit/hours"

    assert {:ok, %{source: safe_source, return_to: "/staff/dashboard"}} =
             StaffBranchPath.selection_intent(
               "/staff/b/#{ctx.own.slug}/products?search=pizza&unexpected=1",
               "https://evil.example/"
             )

    assert safe_source == "/staff/b/#{ctx.own.slug}/products?search=pizza"

    for invalid <- [
          "https://evil.example/",
          "//evil.example/x",
          "/staff/franchise/brand",
          "/staff/b/#{ctx.own.slug}/invented"
        ] do
      assert StaffBranchPath.selection_path(invalid, "/staff/dashboard") == nil
    end

    assert StaffBranchPath.contextual_navigation_path(
             "/staff/b/#{ctx.own.slug}/integrations/dadata",
             nil,
             "/staff/dashboard"
           ) == "/staff/b/#{ctx.own.slug}/integrations/dadata"

    assert StaffBranchPath.contextual_navigation_path(target, ctx.own, "/staff/dashboard") ==
             target
  end

  test "comparison navigation preserves only an explicit report period", ctx do
    target = "/staff/analytics/comparison"

    source =
      "/staff/b/#{ctx.own.slug}/statistics?tab=sales&period=custom&from=2026-11-01&to=2026-11-14&branch_id=#{ctx.own.id}&link_id=untrusted"

    for scope <- [ctx.own, nil] do
      result = StaffBranchPath.contextual_navigation_path(target, scope, source)
      uri = URI.parse(result)

      assert uri.path == target

      assert URI.decode_query(uri.query) == %{
               "period" => "custom",
               "from" => "2026-11-01",
               "to" => "2026-11-14"
             }
    end

    assert StaffBranchPath.contextual_navigation_path(
             target,
             ctx.own,
             "/staff/b/#{ctx.own.slug}/analytics/sources"
           ) == target
  end

  test "analytics navigation opens chooser outside reports and keeps direct report links inside",
       ctx do
    orders = "/staff/b/#{ctx.own.slug}/orders?status=new&unexpected=1"
    sales = "/staff/b/#{ctx.own.slug}/statistics?period=month&unexpected=1"
    assert StaffBranchPath.contextual_navigation_path(sales, ctx.own, orders) == sales

    chooser = StaffBranchPath.contextual_navigation_path(sales, nil, orders)
    assert URI.parse(chooser).path == "/staff/branches/select"

    params = URI.decode_query(URI.parse(chooser).query)

    assert params == %{
             "from" => "/staff/b/#{ctx.own.slug}/statistics?period=month",
             "return_to" => "/staff/b/#{ctx.own.slug}/orders?status=new"
           }

    network =
      StaffBranchPath.contextual_navigation_path("/staff/network/sales", nil, "/staff/network")

    assert network == "/staff/network/sales"

    inside =
      "/staff/b/#{ctx.own.slug}/analytics/sources?period=custom&from=2026-11-01&to=2026-11-07"

    assert StaffBranchPath.contextual_navigation_path(
             "/staff/b/#{ctx.own.slug}/analytics/funnel",
             ctx.own,
             inside
           ) ==
             "/staff/b/#{ctx.own.slug}/analytics/funnel?from=2026-11-01&period=custom&to=2026-11-07"

    assert StaffBranchPath.contextual_navigation_path("/staff/network/advertising", nil, orders) ==
             "/staff/network/advertising"
  end

  test "network analytics skips branch chooser while branch reports preserve filters and sanitize returns",
       ctx do
    legacy = "/staff/analytics/sources?period=custom&from=2026-11-01&to=2026-11-07&unexpected=1"

    assert StaffBranchPath.selection_intent(legacy, "/staff/dashboard") == :error
    assert StaffBranchPath.selection_path(legacy, "/staff/dashboard") == nil
    assert StaffBranchPath.selection_destination(legacy, ctx.second.slug) == :error

    source =
      "/staff/b/#{ctx.own.slug}/analytics/sources?period=custom&from=2026-11-01&to=2026-11-07&unexpected=1"

    assert {:ok, %{source: canonical, return_to: back}} =
             StaffBranchPath.selection_intent(
               source,
               "/staff/b/#{ctx.own.slug}/orders?status=new&evil=1"
             )

    assert canonical ==
             "/staff/b/#{ctx.own.slug}/analytics/sources?from=2026-11-01&period=custom&to=2026-11-07"

    assert back == "/staff/b/#{ctx.own.slug}/orders?status=new"

    assert {:ok, destination} = StaffBranchPath.selection_destination(canonical, ctx.second.slug)

    assert destination ==
             "/staff/b/#{ctx.second.slug}/analytics/sources?from=2026-11-01&period=custom&to=2026-11-07"

    assert {:ok, %{return_to: "/staff/dashboard"}} =
             StaffBranchPath.selection_intent(source, "https://evil.example/")

    assert StaffBranchPath.selection_report_section(source) == "sources"
    assert StaffBranchPath.selection_report_section("/staff/statistics") == nil

    assert StaffBranchPath.selection_path("/staff/analytics/comparison", "/staff/dashboard") ==
             nil
  end

  test "selection intent preserves new order while ordinary scope switching keeps its list",
       ctx do
    source = "/staff/b/#{ctx.own.slug}/orders/new"

    assert {:ok, %{source: ^source}} =
             StaffBranchPath.selection_intent(source, "/staff/dashboard")

    assert {:ok, destination} = StaffBranchPath.selection_destination(source, ctx.second.slug)
    assert destination == "/staff/b/#{ctx.second.slug}/orders/new"

    selected =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <>
          URI.encode_query(%{"from" => source, "selection" => "true"})
      )

    assert redirected_to(selected) == "/staff/b/#{ctx.second.slug}/orders/new"

    ordinary =
      get(
        ctx.conn,
        "/staff/branches/select/#{ctx.second.id}?" <> URI.encode_query(%{"from" => source})
      )

    assert redirected_to(ordinary) == "/staff/b/#{ctx.second.slug}/orders"

    assert StaffBranchPath.selection_destination(
             "https://evil.example/orders/new",
             ctx.second.slug
           ) == :error
  end
end
