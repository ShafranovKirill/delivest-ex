defmodule DelivestWeb.Staff.MenuLive.PopularTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Popular

  test "static page has the shared product navigation before LiveView connects", %{conn: conn} do
    branch = insert(:branch)
    conn = sign_in(conn, branch, ["products.read", "products.update"])

    document =
      conn
      |> get(~p"/staff/b/#{branch}/menu/popular")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert Enum.count(
             LazyHTML.query(document, "#staff-context-navigation #staff-section-navigation")
           ) == 1

    assert Enum.count(
             LazyHTML.query(
               document,
               "#staff-context-navigation #staff-section-navigation #product-section-tab-collections[aria-current='page']"
             )
           ) == 1

    assert Enum.count(LazyHTML.query(document, "#staff-header #staff-section-navigation")) == 1
    assert Enum.count(LazyHTML.query(document, "#staff-section-navigation")) == 1
    assert Enum.count(LazyHTML.query(document, "#staff-header-page-title")) == 1
  end

  test "popular page uses one shared navigation and authorized header Save action", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    assert has_element?(
             lv,
             "#staff-context-navigation #staff-section-navigation #product-section-tab-collections[aria-current='page']"
           )

    assert has_element?(lv, "#staff-header-page-title", "Popular products")

    assert has_element?(
             lv,
             "#staff-header .staff-header-back[href='/staff/b/#{branch.slug}/products/collections'][aria-label='Back']"
           )

    refute has_element?(lv, "#collections-tab-popular")
    refute has_element?(lv, "#collections-tab-suggested")
    refute has_element?(lv, "#staff-header-context")

    assert Enum.count(
             LazyHTML.query(LazyHTML.from_fragment(render(lv)), "#staff-section-navigation")
           ) == 1

    assert has_element?(
             lv,
             "#popular-toolbar .staff-page-toolbar-actions button[form='popular-settings']"
           )

    refute has_element?(lv, "#popular-toolbar #popular-more-actions #popular-add-products")

    refute has_element?(lv, "#popular-toolbar .staff-page-toolbar-actions details > summary")
  end

  defp sign_in(conn, branch, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: staff, branch: branch)
    init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
  end

  test "manual mode picks and unpicks products", %{conn: conn} do
    branch = insert(:branch)
    product = insert_branch_product(branch.id, name: "Пицца")

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    lv
    |> form("#popular-settings", popular: %{mode: "manual"})
    |> render_submit()

    lv |> element("#popular-add-products") |> render_click()
    lv |> element("#popular-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#popular-picker-product-#{product.id} input") |> render_click()
    assert Popular.list_products(branch.id) == []
    lv |> element("#popular-picker button[phx-click=save]") |> render_click()
    render(lv)

    assert Enum.map(Popular.list_products(branch.id), & &1.id) == [product.id]
    refute has_element?(lv, "#popular-positions-table th[data-column=reorder]")

    lv |> element("#popular-picked-#{product.id} button[aria-label=Remove]") |> render_click()

    assert Popular.list_products(branch.id) == []
  end

  test "manual collection uses a dedicated drag cell and validates the whole order", %{conn: conn} do
    branch = insert(:branch)
    first = insert_branch_product(branch.id, name: "Pizza")
    second = insert_branch_product(branch.id, name: "Soup")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    {:ok, _} = Popular.update_settings(staff, branch.id, %{"mode" => "manual"})
    {:ok, _} = Popular.replace_products(staff, branch.id, [first.id, second.id])

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    assert has_element?(
             lv,
             "#popular-picked-#{first.id} > td:first-child[data-column=reorder] #drag-popular-#{first.id}.drag-handle[data-move-event=move]"
           )

    refute has_element?(lv, "#popular-positions-table th[data-column=column-0]")
    refute has_element?(lv, "#popular-picked-#{first.id} button[phx-click=move]")
    assert has_element?(lv, "#popular-picked-#{first.id} button[phx-click=remove]")

    lv
    |> element("#popular-positions")
    |> render_hook("reorder_popular", %{"ids" => [second.id, first.id]})

    assert Popular.list_product_ids(branch.id) == [second.id, first.id]

    lv
    |> element("#popular-positions")
    |> render_hook("move", %{"id" => first.id, "direction" => "up"})

    assert Popular.list_product_ids(branch.id) == [first.id, second.id]

    lv
    |> element("#popular-positions")
    |> render_hook("reorder_popular", %{"ids" => [first.id]})

    assert Popular.list_product_ids(branch.id) == [first.id, second.id]

    {:ok, readonly, _} =
      live(sign_in(build_conn(), branch, ["products.read"]), ~p"/staff/b/#{branch}/menu/popular")

    refute has_element?(readonly, "#popular-positions-table th[data-column=reorder]")

    readonly
    |> element("#popular-positions")
    |> render_hook("reorder_popular", %{"ids" => [second.id, first.id]})

    assert Popular.list_product_ids(branch.id) == [first.id, second.id]

    {:ok, _} = Popular.update_settings(staff, branch.id, %{"mode" => "auto"})
    auto_ids = Popular.list_product_ids(branch.id)

    lv
    |> element("#popular-positions")
    |> render_hook("reorder_popular", %{"ids" => [second.id, first.id]})

    assert Popular.get_settings(branch.id).mode == :auto
    assert Popular.list_product_ids(branch.id) == auto_ids
  end

  test "catalog refresh during reorder does not overwrite another editor's order", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    original = for _ <- 1..3, do: insert_branch_product(branch.id).id
    [a, b, c] = original
    {:ok, _} = Popular.update_settings(staff, branch.id, %{"mode" => "manual"})
    {:ok, _} = Popular.replace_products(staff, branch.id, original)

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    {:ok, _} = Popular.reorder(staff, branch.id, [c, a, b])
    send(lv.pid, :catalog_changed)
    assert has_element?(lv, "#popular-picked-#{c} + #popular-picked-#{a}")

    lv
    |> element("#popular-positions")
    |> render_hook("reorder_popular", %{"ids" => [b, a, c], "expected" => original})

    assert Popular.list_product_ids(branch.id) == [c, a, b]

    lv
    |> element("#popular-positions")
    |> render_hook("move", %{"id" => b, "direction" => "up", "expected" => original})

    assert Popular.list_product_ids(branch.id) == [c, a, b]
  end

  test "the page is read-only without products.update", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(sign_in(conn, branch, ["products.read"]), ~p"/staff/b/#{branch}/menu/popular")

    refute has_element?(lv, "button[form=popular-settings]")

    assert has_element?(
             lv,
             "#staff-context-navigation #staff-section-navigation #product-section-tab-collections[aria-current='page']"
           )

    refute has_element?(lv, "#popular-toolbar .staff-page-toolbar-actions")
    refute has_element?(lv, "#popular-add-products")
    assert has_element?(lv, "#popular_show_in_menu[disabled]")
    assert has_element?(lv, "#popular_show_in_cart[disabled]")
  end

  test "display options save independently", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    assert has_element?(lv, "#popular_show_in_menu")
    assert has_element?(lv, "#popular_show_in_cart[checked]")

    lv
    |> form("#popular-settings", popular: %{show_in_menu: "true", show_in_cart: "false"})
    |> render_submit()

    assert %{show_in_menu: true, show_in_cart: false} = Popular.get_settings(branch.id)
  end

  test "mode selection is a draft until Save and survives catalog refresh", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    assert has_element?(lv, "#popular_mode option[value='off'][selected]")
    assert has_element?(lv, "#popular_mode option[value='auto']")
    assert has_element?(lv, "#popular_mode option[value='manual']")
    refute has_element?(lv, "#popular_auto_limit")

    lv |> form("#popular-settings", popular: %{mode: "auto"}) |> render_change()
    assert has_element?(lv, "#popular_auto_limit")
    assert has_element?(lv, "#popular-settings-dirty")
    assert has_element?(lv, "#popular-off-empty")
    assert Popular.get_settings(branch.id).mode == :off

    lv |> form("#popular-settings", popular: %{mode: "off"}) |> render_change()
    refute has_element?(lv, "#popular-settings-dirty")

    lv |> form("#popular-settings", popular: %{mode: "auto"}) |> render_change()

    send(lv.pid, :catalog_changed)
    assert has_element?(lv, "#popular_auto_limit")
    assert has_element?(lv, "#popular-settings-dirty")

    lv |> form("#popular-settings", popular: %{mode: "auto", auto_limit: "0"}) |> render_submit()
    assert has_element?(lv, "#popular_auto_limit")
    assert Popular.get_settings(branch.id).mode == :off

    lv |> form("#popular-settings", popular: %{mode: "auto", auto_limit: "4"}) |> render_submit()
    assert Popular.get_settings(branch.id).mode == :auto
    refute has_element?(lv, "#popular-settings-dirty")
    assert has_element?(lv, "#popular-preview-auto")
  end

  test "auto mode offers an authorized refresh", %{conn: conn} do
    branch = insert(:branch)

    {:ok, editable, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    editable |> form("#popular-settings", popular: %{mode: "auto"}) |> render_submit()
    assert has_element?(editable, "#popular-toolbar #popular-recalculate")
    assert has_element?(editable, "#popular-toolbar-more-actions #popular-positions-columns")

    assert has_element?(
             editable,
             "#popular-toolbar .staff-page-toolbar-actions details > summary",
             "More"
           )

    editable |> element("#popular-recalculate") |> render_click()
    assert Popular.get_settings(branch.id).calculated_at

    {:ok, readonly, _} =
      live(sign_in(build_conn(), branch, ["products.read"]), ~p"/staff/b/#{branch}/menu/popular")

    refute has_element?(readonly, "#popular-recalculate")
  end

  test "picker keeps draft through search and discards it on cancel", %{conn: conn} do
    branch = insert(:branch)
    product = insert_branch_product(branch.id, name: "Борщ")

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["products.read", "products.update"]),
        ~p"/staff/b/#{branch}/menu/popular"
      )

    lv |> form("#popular-settings", popular: %{mode: "manual"}) |> render_submit()
    lv |> element("#popular-add-products") |> render_click()
    refute has_element?(lv, "#popular-picker-product-#{product.id}")
    lv |> element("#popular-picker button[phx-click=collapse]") |> render_click()
    lv |> element("#popular-picker-product-#{product.id} input") |> render_click()
    lv |> form("#popular-picker-search", %{search: "нет"}) |> render_change()
    assert has_element?(lv, "#popular-picker-categories", "No products")
    lv |> form("#popular-picker-search", %{search: "Борщ"}) |> render_change()
    assert has_element?(lv, "#popular-picker-product-#{product.id} input[checked]")

    lv
    |> element("#popular-picker button.staff-button-outline[phx-click=cancel]")
    |> render_click()

    render(lv)
    assert Popular.list_products(branch.id) == []
  end
end
