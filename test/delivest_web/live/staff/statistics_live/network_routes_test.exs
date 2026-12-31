defmodule DelivestWeb.Staff.StatisticsLive.NetworkRoutesTest do
  use DelivestWeb.ConnCase, async: false

  @moduletag :repeatable_read

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Features

  @all_routes ~w(/staff/network /staff/network/comparison /staff/network/sales
                 /staff/network/products /staff/network/categories /staff/network/orders
                 /staff/network/cancellations /staff/network/channels /staff/network/sources
                 /staff/network/funnel /staff/network/customers /staff/network/advertising)

  defp enable_optional_reports(branch \\ nil) do
    for feature <-
          ~w(analytics_extended analytics_franchise analytics_links analytics_funnel yandex_ads yandex_costs) do
      assert {:ok, _} = Features.configure(feature, :franchise, true, actor: "host")

      if branch do
        assert {:ok, _} = Features.configure(feature, {:branch, branch.id}, true, actor: "host")
      end
    end
  end

  test "all 12 direct URLs open for franchise reader without an assigned branch", %{conn: conn} do
    branch = insert(:branch)
    enable_optional_reports(branch)
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    for path <- @all_routes do
      view =
        case live(conn, path <> "?period=today") do
          {:ok, view, _} ->
            view

          {:error, {:redirect, %{to: target}}} when path == "/staff/network/comparison" ->
            {:ok, view, _} = live(conn, target)
            view

          other ->
            flunk("#{path}: #{inspect(other)}")
        end

      assert has_element?(view, "#staff-page-header") or has_element?(view, "#advertising-period")

      assert has_element?(view, "#sidebar-overview-network[data-active='true']")
    end

    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: admin, branch: branch)

    admin_conn =
      init_test_session(recycle(conn), %{"staff_id" => admin.id, "active_branch_id" => branch.id})

    for path <- @all_routes do
      view =
        case live(admin_conn, path <> "?period=today") do
          {:ok, view, _} ->
            view

          {:error, {:redirect, %{to: target}}} when path == "/staff/network/comparison" ->
            {:ok, view, _} = live(admin_conn, target)
            view
        end

      assert has_element?(view, "#staff-page-header") or has_element?(view, "#advertising-period")

      assert has_element?(view, "#sidebar-overview-network[data-active='true']")
    end
  end

  test "unrelated read roles cannot open direct network URLs", %{conn: conn} do
    enable_optional_reports()

    for permissions <- [
          ["statistics.read", "statistics.network"],
          ["statistics.read"],
          ["finance.read"],
          []
        ] do
      staff = insert(:staff, role: insert(:role, permissions: permissions))
      role_conn = init_test_session(conn, %{"staff_id" => staff.id})

      for path <- @all_routes do
        assert {:error, {:redirect, %{to: target}}} = live(role_conn, path)
        refute String.starts_with?(target, "/staff/network")
      end
    end
  end

  test "core report URLs lock the selected network tab", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    for {path, tab} <- [
          {"/staff/network", "sales"},
          {"/staff/network/sales", "sales"},
          {"/staff/network/products", "products"},
          {"/staff/network/categories", "categories"},
          {"/staff/network/orders", "orders"},
          {"/staff/network/cancellations", "cancelled"}
        ] do
      {:ok, view, _} = live(conn, path <> "?period=today")
      assert has_element?(view, "#statistics-filter")
      assert :sys.get_state(view.pid).socket.assigns.tab == tab
      assert :sys.get_state(view.pid).socket.assigns.current_branch == nil
    end

    {:ok, view, _} = live(conn, "/staff/network/products?period=yesterday")
    assert :sys.get_state(view.pid).socket.assigns.preset == "yesterday"
    view |> form("#statistics-filter", %{"period" => "today"}) |> render_change()
    assert String.starts_with?(assert_patch(view), "/staff/network/products?")
    assert :sys.get_state(view.pid).socket.assigns.tab == "products"
  end

  test "network overview keeps sales disclosures on the page", %{conn: conn} do
    insert(:branch)
    insert(:branch)
    assert {:ok, _} = Features.configure("analytics_franchise", :franchise, true, actor: "host")
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network?period=today")

    assert has_element?(view, "#staff-header-page-actions #network-compare-button")
    refute has_element?(view, "main #network-compare-button")
    refute has_element?(view, "#staff-page-header", "All branches")
    refute has_element?(view, "#staff-page-header", "Time zone")
    refute has_element?(view, "#staff-page-header", "Updated at")

    refute has_element?(
             view,
             "#statistics-sales-detail",
             "Completed orders by network time zone creation date"
           )

    refute has_element?(view, "#network-overview-tabs")

    assert has_element?(view, "#network-products-detail #network-products")
    assert has_element?(view, "#network-categories-detail #network-categories")
    assert has_element?(view, "#network-branches-detail #network-sales-branches")
    assert has_element?(view, "#network-sales-breakdown > summary")
    assert has_element?(view, "#statistics-chart-revenue-data > summary")
    refute has_element?(view, "main h2", "Top 5 products")
    refute has_element?(view, "main h2", "Top 5 categories")
    refute has_element?(view, "#main-sidebar a[href='/staff/network/sales']")
    refute has_element?(view, "#statistics-refunds-link")
    refute has_element?(view, "#statistics-heatmap-branch-select")
  end

  test "comparison selects two branches and keeps them through a period change", %{conn: conn} do
    first = insert(:branch)
    second = insert(:branch)
    third = insert(:branch)
    assert {:ok, _} = Features.configure("analytics_franchise", :franchise, true, actor: "host")
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network?period=today")

    assert has_element?(view, "#statistics-filter")
    view |> element("#staff-header-page-actions #network-compare-button") |> render_click()
    assert has_element?(view, "#network-comparison-panel")

    view
    |> form("#network-comparison-form", %{"left" => first.id, "right" => second.id})
    |> render_change()

    assert has_element?(view, "#network-compare-#{first.id}")
    assert has_element?(view, "#network-compare-#{second.id}")
    refute has_element?(view, "#network-compare-#{third.id}")

    view |> form("#statistics-filter", %{"period" => "yesterday"}) |> render_change()
    assert String.contains?(assert_patch(view), "period=yesterday")
    assert has_element?(view, "#network-comparison-panel")
    assert has_element?(view, "#network-compare-#{first.id}")
    assert has_element?(view, "#network-compare-#{second.id}")
  end

  test "network product and category details keep same names separate by branch", %{conn: conn} do
    first = insert(:branch, name: "East")
    second = insert(:branch, name: "West")
    east_category = insert(:category, name: "Meals")
    west_category = insert(:category, name: "Meals")
    {:ok, _} = Delivest.Relations.attach(Delivest.Repo, first.id, :category, east_category.id)
    {:ok, _} = Delivest.Relations.attach(Delivest.Repo, second.id, :category, west_category.id)

    east_product =
      insert_branch_product(first.id, name: "Soup", price: 1_000, category_id: east_category.id)

    west_product =
      insert_branch_product(second.id, name: "Soup", price: 2_000, category_id: west_category.id)

    east_uncategorized = insert_branch_product(first.id, name: "Tea", price: 300)
    west_uncategorized = insert_branch_product(second.id, name: "Tea", price: 400)

    for {branch, product} <- [
          {first, east_product},
          {second, west_product},
          {first, east_uncategorized},
          {second, west_uncategorized}
        ] do
      branch.id
      |> order_fixture(product: product)
      |> Ecto.Changeset.change(status: :completed)
      |> Delivest.Repo.update!()
    end

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network?period=today")
    products = :sys.get_state(view.pid).socket.assigns.products
    categories = :sys.get_state(view.pid).socket.assigns.categories

    assert Enum.sort(
             Enum.map(Enum.filter(products, &(&1.title == "Soup")), &{&1.branch_id, &1.revenue})
           ) ==
             Enum.sort([{first.id, 1_000}, {second.id, 2_000}])

    assert Enum.sort(
             Enum.map(
               Enum.filter(categories, &(&1.title == "Meals")),
               &{&1.branch_id, &1.revenue}
             )
           ) ==
             Enum.sort([{first.id, 1_000}, {second.id, 2_000}])

    assert Enum.sort(
             Enum.map(Enum.filter(categories, &is_nil(&1.key)), &{&1.branch_id, &1.revenue})
           ) ==
             Enum.sort([{first.id, 300}, {second.id, 400}])

    assert has_element?(view, "#network-products [data-column=branch]", "East")
    assert has_element?(view, "#network-products [data-column=branch]", "West")
    assert has_element?(view, "#network-categories [data-column=branch]", "East")
    assert has_element?(view, "#network-categories [data-column=branch]", "West")
    assert has_element?(view, "#network-product-#{first.id}-#{east_product.id}")
    assert has_element?(view, "#network-product-#{second.id}-#{west_product.id}")
    assert has_element?(view, "#network-category-#{first.id}-#{east_category.id}")
    assert has_element?(view, "#network-category-#{second.id}-#{west_category.id}")
    assert has_element?(view, "#network-category-#{first.id}-none")
    assert has_element?(view, "#network-category-#{second.id}-none")

    assert has_element?(
             view,
             "#network-product-#{first.id}-#{east_product.id} [data-column=branch]",
             "East"
           )

    assert has_element?(
             view,
             "#network-product-#{second.id}-#{west_product.id} [data-column=branch]",
             "West"
           )

    assert has_element?(
             view,
             "#network-product-#{first.id}-#{east_product.id} [data-column=revenue]",
             "10 ₽"
           )

    assert has_element?(
             view,
             "#network-product-#{second.id}-#{west_product.id} [data-column=revenue]",
             "20 ₽"
           )

    assert has_element?(view, "#network-category-#{first.id}-none [data-column=revenue]", "3 ₽")
    assert has_element?(view, "#network-category-#{second.id}-none [data-column=revenue]", "4 ₽")
  end

  test "network URL strips branch filters and query tab overrides", %{conn: conn} do
    enable_optional_reports()
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    assert {:error, {:redirect, %{to: "/staff/network/products?period=today"}}} =
             live(conn, "/staff/network/products?period=today&branch_id=forged&tab=orders")

    assert {:error, {:redirect, %{to: "/staff/network/advertising?period=today"}}} =
             live(conn, "/staff/network/advertising?period=today&branch_ids[]=forged&tab=orders")
  end

  test "legacy permitted branch URL enters branch report without franchise read", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["statistics.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    assert {:error, {:redirect, %{to: target}}} =
             live(conn, "/staff/statistics?branch_id=#{branch.id}&period=today")

    assert target == "/staff/b/#{branch.slug}/statistics?period=today"

    assert {:error, {:redirect, %{to: denied}}} =
             live(conn, "/staff/statistics?branch_id=forged&period=today")

    refute String.starts_with?(denied, "/staff/network")
  end

  test "legacy explicit branch uses its own feature gate", %{conn: conn} do
    preferred = insert(:branch)
    target = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["statistics.read"]))
    for branch <- [preferred, target], do: insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} =
             Features.configure("analytics_basic", {:branch, preferred.id}, false, actor: "host")

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => preferred.id})

    assert {:error, {:redirect, %{to: path}}} =
             live(conn, "/staff/statistics?branch_id=#{target.id}&period=today")

    assert path == "/staff/b/#{target.slug}/statistics?period=today"
  end

  test "advertising revocation closes the open report and fresh navigation", %{conn: conn} do
    enable_optional_reports()
    role = insert(:role, permissions: ["franchise.read"])
    staff = insert(:staff, role: role)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/advertising")

    role |> Ecto.Changeset.change(permissions: []) |> Delivest.Repo.update!()
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :role_updated)
    assert_redirect(view)
    assert {:error, {:redirect, _}} = live(conn, "/staff/network/advertising")
  end

  test "disabling a report feature closes the open network page", %{conn: conn} do
    branch = insert(:branch)
    enable_optional_reports(branch)
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/sources")

    assert {:ok, _} = Features.configure("analytics_links", :franchise, false, actor: "host")
    send(view.pid, :features_changed)
    assert_redirect(view)
    assert {:error, {:redirect, _}} = live(conn, "/staff/network/sources")
  end

  test "receiptless orders stay in network totals with identity coverage disclosed", %{conn: conn} do
    branch = insert(:branch)
    enable_optional_reports(branch)
    order = order_fixture(branch.id, price: 4_200)
    Delivest.Repo.update!(Ecto.Changeset.change(order, status: :completed))

    Delivest.Repo.query!("DELETE FROM analytics_order_identities WHERE order_id=$1::uuid", [
      Ecto.UUID.dump!(order.id)
    ])

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/channels?period=today")

    assert has_element?(view, "#statistics-unknown-identity-coverage", "1")
    assert :sys.get_state(view.pid).socket.assigns.report.totals["completed"] == 1
    assert :sys.get_state(view.pid).socket.assigns.report.totals["revenue"] == 4_200
  end
end
