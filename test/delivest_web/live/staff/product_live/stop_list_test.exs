defmodule DelivestWeb.Staff.ProductLive.StopListTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Net
  alias Delivest.Net.Stops

  defp sign_in(conn, branch, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: staff, branch: branch)
    init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
  end

  setup do
    branch = insert(:branch, is_active: true)
    %{branch: branch, soup: insert_branch_product(branch.id, name: "Борщ")}
  end

  test "legacy page size and out-of-range page canonicalize after filtering", ctx do
    products =
      for n <- 1..21,
          do: insert_branch_product(ctx.branch.id, name: "Match #{n}")

    {:ok, _} = Stops.replace_external(ctx.branch.id, :frontpad, Enum.map(products, & &1.id))
    conn = sign_in(ctx.conn, ctx.branch, ["products.read"])

    {:error, {:live_redirect, %{to: canonical}}} =
      live(conn, ~p"/staff/b/#{ctx.branch}/products/stops?search=Match&page=99&page_size=25")

    query = canonical |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert URI.parse(canonical).path == ~p"/staff/b/#{ctx.branch}/products/stops"
    assert query["search"] == "Match"
    assert query["page_size"] == "20"
    assert query["page"] == "2"

    {:ok, view, _} = live(conn, canonical)
    assert Enum.count(products, &has_element?(view, "#stop-list-#{&1.id}")) == 1
  end

  test "an operator stops a product, filters the stopped ones and lifts it", ctx do
    insert_branch_product(ctx.branch.id, name: "Пельмени")

    {:ok, lv, html} =
      live(
        sign_in(ctx.conn, ctx.branch, ["products.read", "stops.update"]),
        ~p"/staff/b/#{ctx.branch}/products/stops"
      )

    refute html =~ "Пельмени"
    lv |> element("#stop-add-products") |> render_click()
    lv |> element("#stop-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#stop-picker-product-#{ctx.soup.id} input") |> render_click()
    refute Stops.stopped?(ctx.branch.id, ctx.soup.id)
    lv |> element("#stop-picker button[phx-click=save]") |> render_click()
    render(lv)

    assert Stops.stopped?(ctx.branch.id, ctx.soup.id)

    lv |> element("#stop-add-products") |> render_click()
    lv |> element("#stop-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#stop-picker-product-#{ctx.soup.id} input") |> render_click()
    lv |> element("#stop-picker button.staff-button-outline[phx-click=cancel]") |> render_click()
    render(lv)
    assert Stops.stopped?(ctx.branch.id, ctx.soup.id)

    lv |> element("#stop-add-products") |> render_click()
    lv |> element("#stop-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#stop-picker-product-#{ctx.soup.id} input") |> render_click()
    lv |> element("#stop-picker button[phx-click=save]") |> render_click()
    render(lv)
    refute Stops.stopped?(ctx.branch.id, ctx.soup.id)

    lv |> element("#stop-add-products") |> render_click()
    lv |> element("#stop-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#stop-picker-product-#{ctx.soup.id} input") |> render_click()
    lv |> element("#stop-picker button[phx-click=save]") |> render_click()
    render(lv)
    assert Stops.stopped?(ctx.branch.id, ctx.soup.id)

    html = render(lv)
    assert html =~ "Борщ"
    refute html =~ "Пельмени"

    lv |> element("#product-stop-#{ctx.soup.id} button[phx-click=resume]") |> render_click()
    refute Stops.stopped?(ctx.branch.id, ctx.soup.id)
  end

  test "a stop selection opened before another edit preserves the newer changes", ctx do
    other = insert_branch_product(ctx.branch.id, name: "Пельмени")
    conn = sign_in(ctx.conn, ctx.branch, ["products.read", "stops.update"])
    path = ~p"/staff/b/#{ctx.branch}/products/stops"
    {:ok, first, _} = live(conn, path)
    {:ok, second, _} = live(conn, path)

    for {view, product} <- [{first, ctx.soup}, {second, other}] do
      view |> element("#stop-add-products") |> render_click()
      view |> element("#stop-picker button[phx-click=collapse]") |> render_click()
      view |> element("#stop-picker-product-#{product.id} input") |> render_click()
    end

    first |> element("#stop-picker button[phx-click=save]") |> render_click()
    assert has_element?(first, "#stop-list-#{ctx.soup.id}")
    second |> element("#stop-picker button[phx-click=save]") |> render_click()

    assert has_element?(second, "#stop-picker")
    assert Stops.stopped?(ctx.branch.id, ctx.soup.id)
    refute Stops.stopped?(ctx.branch.id, other.id)
  end

  test "without stops.update the list is read only", ctx do
    {:ok, lv, _html} =
      live(
        sign_in(ctx.conn, ctx.branch, ["products.read"]),
        ~p"/staff/b/#{ctx.branch}/products/stops"
      )

    refute has_element?(lv, "#product-stop-#{ctx.soup.id} button")
    refute has_element?(lv, "#stop-add-products")
  end

  test "stop-list search and category persist in the URL", ctx do
    category = insert(:category)
    {:ok, _} = Delivest.Relations.attach(Delivest.Repo, ctx.branch.id, :category, category.id)
    soup = Delivest.Repo.update!(Ecto.Changeset.change(ctx.soup, category_id: category.id))
    other = insert_branch_product(ctx.branch.id, name: "Суп", category_id: category.id)
    {:ok, _} = Stops.replace_external(ctx.branch.id, :frontpad, [soup.id, other.id])

    {:ok, lv, _} =
      live(
        sign_in(ctx.conn, ctx.branch, ["products.read"]),
        ~p"/staff/b/#{ctx.branch}/products/stops?search=Борщ&category_id=#{category.id}"
      )

    assert has_element?(lv, "#stop-list-#{soup.id}")
    refute has_element?(lv, "#stop-list-#{other.id}")
    assert has_element?(lv, "#stop-list-filter input[name=search][value='Борщ']")
    lv |> element("#stop-list-filter-bar a", "Reset") |> render_click()
    assert_patch(lv, ~p"/staff/b/#{ctx.branch}/products/stops")
    assert has_element?(lv, "#stop-list-#{other.id}")
  end

  test "products are recommended and searched", ctx do
    insert_branch_product(ctx.branch.id, name: "Пельмени")

    {:ok, lv, _html} =
      live(
        sign_in(ctx.conn, ctx.branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{ctx.branch}/products/suggested"
      )

    lv |> element("#suggested-add-products") |> render_click()
    lv |> element("#suggested-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#suggested-picker-product-#{ctx.soup.id} input") |> render_click()
    assert {:ok, %{suggested: false}} = Net.get_branch_product(ctx.branch.id, ctx.soup.id)
    lv |> element("#suggested-picker button[phx-click=save]") |> render_click()
    render(lv)
    assert {:ok, %{suggested: true}} = Net.get_branch_product(ctx.branch.id, ctx.soup.id)
    assert has_element?(lv, "#suggested-list-#{ctx.soup.id}")
    refute has_element?(lv, "#suggested-list-#{ctx.soup.id} input")

    lv |> element("#suggested-list-#{ctx.soup.id} button[phx-click=remove]") |> render_click()
    assert {:ok, %{suggested: false}} = Net.get_branch_product(ctx.branch.id, ctx.soup.id)
    refute has_element?(lv, "#suggested-list-#{ctx.soup.id}")
  end

  test "a recommendation selection opened before another edit preserves the newer changes", ctx do
    other = insert_branch_product(ctx.branch.id, name: "Пельмени")
    conn = sign_in(ctx.conn, ctx.branch, ["products.read", "products.update"])
    path = ~p"/staff/b/#{ctx.branch}/products/suggested"
    {:ok, first, _} = live(conn, path)
    {:ok, second, _} = live(conn, path)

    for {view, product} <- [{first, ctx.soup}, {second, other}] do
      view |> element("#suggested-add-products") |> render_click()
      view |> element("#suggested-picker button[phx-click=collapse]") |> render_click()
      view |> element("#suggested-picker-product-#{product.id} input") |> render_click()
    end

    first |> element("#suggested-picker button[phx-click=save]") |> render_click()
    assert has_element?(first, "#suggested-list-#{ctx.soup.id}")
    second |> element("#suggested-picker button[phx-click=save]") |> render_click()

    assert has_element?(second, "#suggested-picker")
    assert {:ok, %{suggested: true}} = Net.get_branch_product(ctx.branch.id, ctx.soup.id)
    assert {:ok, %{suggested: false}} = Net.get_branch_product(ctx.branch.id, other.id)
  end

  test "the sidebar exposes menu and local navigation exposes product pages", ctx do
    conn = sign_in(ctx.conn, ctx.branch, ["categories.read", "products.read", "orders.read"])

    {:ok, lv, html} =
      live(
        conn,
        ~p"/staff/b/#{ctx.branch}/products/stops"
      )

    assert html =~ ~s(id="nav-section-main")
    assert html =~ ~s(href="/staff/b/#{ctx.branch.slug}/products")

    assert has_element?(
             lv,
             ~s(#staff-context-navigation a[href="/staff/b/#{ctx.branch.slug}/products/collections"])
           )

    refute html =~ ~s(id="nav-group-orders")
    assert html =~ ~s(href="/staff/b/#{ctx.branch.slug}/orders")

    {:ok, collections, _} = live(conn, ~p"/staff/b/#{ctx.branch}/products/collections")

    assert has_element?(
             collections,
             ~s(#collections-suggested a[href="/staff/b/#{ctx.branch.slug}/products/suggested"])
           )

    assert has_element?(
             collections,
             ~s(#collections-popular a[href="/staff/b/#{ctx.branch.slug}/menu/popular"])
           )
  end

  test "the sidebar splits branch pages from network pages", ctx do
    {:ok, lv, _html} =
      live(
        sign_in(ctx.conn, ctx.branch, ["products.read", "clients.read"]),
        ~p"/staff/b/#{ctx.branch}/products/tags"
      )

    assert has_element?(lv, "#header-branch-static", ctx.branch.name)

    refute has_element?(
             lv,
             ~s(#nav-section-branch a[href="/staff/b/#{ctx.branch.slug}/products/stops"])
           )

    assert has_element?(lv, ~s(#nav-section-main a[href="/staff/clients"]))

    assert has_element?(
             lv,
             ~s(#sidebar-group-menu[open] #sidebar-product-section-tab-tags[href="/staff/b/#{ctx.branch.slug}/products/tags"][aria-current="page"])
           )

    assert has_element?(
             lv,
             ~s(#nav-section-main a[href="/staff/b/#{ctx.branch.slug}/products"])
           )
  end
end
