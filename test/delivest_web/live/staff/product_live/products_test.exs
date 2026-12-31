defmodule DelivestWeb.Staff.ProductLive.ProductsTest do
  use DelivestWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.{Repo, Relations}
  alias DelivestWeb.Staff.ProductLive.ProductTags

  test "foreign product id cannot open branch editor", %{conn: conn} do
    branch = insert(:branch)
    other_branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    foreign = insert_branch_product(other_branch.id, name: "Foreign product")
    local = insert_branch_product(branch.id, name: "Local product")
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/products")
    assert has_element?(view, "#product-row-#{local.id}")
    refute has_element?(view, "#product-row-#{foreign.id}")

    render_hook(view, "delete_click", %{"id" => foreign.id})
    render_hook(view, "confirm_delete", %{})
    render_hook(view, "select_products", %{"ids" => [local.id, foreign.id]})
    refute has_element?(view, "#product-selection-bar")
    render_hook(view, "bulk_delete_click", %{})
    render_hook(view, "confirm_bulk_delete", %{})

    assert is_nil(Repo.reload!(local).deleted_at)
    assert is_nil(Repo.reload!(foreign).deleted_at)

    assert {:error, {:live_redirect, %{to: target}}} =
             live(conn, ~p"/staff/b/#{branch}/products/#{foreign.id}/edit")

    assert target == ~p"/staff/b/#{branch}/products"
    assert Repo.reload!(foreign).name == "Foreign product"
  end

  test "the product editor saves a combo group with a branch dish and a surcharge", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    dish = insert_menu_dish(branch, name: "Burger", price: 35_000)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/new")

    lv
    |> form("#product-form", product: %{name: "Lunch combo", price: "450", is_combo: true})
    |> render_change()

    assert has_element?(lv, "#product-combo-editor")
    lv |> element("#product-combo-editor button[phx-click='add_combo_group']") |> render_click()

    lv
    |> element(
      "#product-combo-editor button[phx-value-group='0'][phx-value-index='0'][phx-click*='pick_combo_option']"
    )
    |> render_click()

    lv |> element("#combo-product-picker button[phx-click='collapse']") |> render_click()
    lv |> element("#combo-product-picker-product-#{dish.id} input") |> render_click()
    lv |> element("#combo-product-picker button[phx-click='save']") |> render_click()
    assert has_element?(lv, "#product-combo-editor button", dish.name)

    lv
    |> form("#product-form",
      product: %{name: "Lunch combo", price: "450", is_combo: true},
      combo: %{
        "groups" => %{
          "0" => %{
            "name" => "Main",
            "required" => "true",
            "options" => %{"0" => %{"component_product_id" => dish.id, "price" => "25"}}
          }
        }
      }
    )
    |> render_submit()

    saved = Repo.get_by!(Delivest.Net.Product, name: "Lunch combo")
    assert saved.is_combo

    assert [%{name: "Main", required: true, options: [%{component_product_id: id, price: "25"}]}] =
             Delivest.Net.Combos.load(saved.id)

    assert id == dish.id
  end

  test "the product editor rejects a combo component from another branch" do
    branch = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    dish = insert_menu_dish(other, name: "Other branch dish")
    combo = insert_branch_product(branch.id, name: "Combo", is_combo: true)
    staff = Repo.preload(staff, [:role, :branches])

    assert {:error, :invalid_combo} =
             Delivest.Net.Combos.replace(staff, combo, branch.id, [
               %{
                 "name" => "Main",
                 "required" => "true",
                 "options" => [%{"component_product_id" => dish.id, "price" => "0"}]
               }
             ])

    assert Delivest.Net.Combos.load(combo.id) == []
  end

  test "changing a combo to a dish removes its private groups", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    dish = insert_menu_dish(branch, name: "Burger")
    combo = insert_branch_product(branch.id, name: "Lunch", is_combo: true)
    actor = Repo.preload(staff, [:role, :branches])

    assert {:ok, _} =
             Delivest.Net.Combos.replace(actor, combo, branch.id, [
               %{
                 "name" => "Main",
                 "required" => true,
                 "options" => [%{"component_product_id" => dish.id, "price" => "0"}]
               }
             ])

    [group_id] = Delivest.Net.Modifiers.group_ids(combo.id)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/#{combo}/edit")

    lv
    |> form("#product-form", product: %{is_combo: false})
    |> render_submit()

    refute Repo.get!(Delivest.Net.Product, combo.id).is_combo
    assert Delivest.Net.Modifiers.group_ids(combo.id) == []
    assert Repo.get(Delivest.Net.ModifierGroup, group_id) == nil
  end

  test "malformed combo form indexes do not terminate the editor", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/new")

    lv
    |> element("#product-form")
    |> render_change(%{
      "product" => %{"name" => "Lunch", "is_combo" => "true"},
      "combo" => %{"groups" => %{"invalid" => %{"name" => "Main"}}}
    })

    assert has_element?(lv, "#product-combo-editor")
  end

  defp insert_menu_dish(branch, attrs) do
    category = insert(:category)
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    insert_branch_product(branch.id, Keyword.put(attrs, :category, category))
  end

  test "product section matches only the branch product namespace" do
    assert ProductTags.section("/staff/b/north/products") == :products
    assert ProductTags.section("/staff/b/north/products/123/edit") == :products
    assert ProductTags.section("/staff/b/north/products/tags/new") == :tags
    assert ProductTags.section("/staff/b/north/products/bulk") == :bulk
    assert ProductTags.section("/staff/b/north/products/operations") == nil
    assert ProductTags.section("/staff/b/north/products-foo") == nil
    assert ProductTags.section("/staff/products") == :products
    assert ProductTags.section("/staff/menu/popular") == :collections
    assert ProductTags.section("/staff/b/north/menu/popular") == :collections
    assert ProductTags.section("/staff/b/north/menu/popular/other") == nil
    assert ProductTags.section("/staff/b/north/menu/popular-other") == nil
  end

  test "static product HTML has selected local navigation before LiveView connects", %{conn: conn} do
    branch = insert(:branch, name: "Center")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    conn = get(conn, ~p"/staff/b/#{branch}/products/tags")
    html = html_response(conn, 200)
    document = LazyHTML.from_document(html)

    refute Enum.empty?(
             LazyHTML.query(
               document,
               "#staff-context-navigation #staff-section-navigation #product-section-tab-tags[aria-current='page']"
             )
           )

    assert Enum.empty?(LazyHTML.query(document, "#staff-header #staff-header-context"))
    assert Enum.any?(LazyHTML.query(document, "#staff-header-page-title"))
    assert Enum.any?(LazyHTML.query(document, "main .staff-page-toolbar-actions"))
  end

  test "branch editor sees a refusal when editing a shared product", %{conn: conn} do
    own = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.read", "products.update"]))
    insert(:staff_branch, staff: staff, branch: own)
    product = insert(:product, name: "Old", price: 100)
    Relations.create_relation(Repo, "Branch", own.id, "Product", product.id)
    Relations.create_relation(Repo, "Branch", other.id, "Product", product.id)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => own.id})

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{own}/products/#{product.id}/edit")

    lv |> form("#product-form", product: %{name: "New", price: 100}) |> render_submit()
    assert has_element?(lv, "#product-save-error")
    assert Repo.get!(Delivest.Net.Product, product.id).name == "Old"
  end

  test "shared product external ID badge follows the current branch", %{conn: conn} do
    own = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    product = insert(:product, name: "Shared badge", description: nil)
    Relations.create_relation(Repo, "Branch", own.id, "Product", product.id)
    Relations.create_relation(Repo, "Branch", other.id, "Product", product.id)

    Repo.insert!(%Delivest.Net.ProductExternalId{
      entity_id: product.id,
      entity_type: "product",
      branch_id: other.id,
      provider: "iiko",
      external_id: "OTHER-ONLY"
    })

    own_conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => own.id})
    {:ok, own_view, _} = live(own_conn, ~p"/staff/b/#{own}/products")

    refute has_element?(
             own_view,
             "td[data-label='External ID']",
             "Specified"
           )

    other_conn =
      init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => other.id})

    {:ok, other_view, _} = live(other_conn, ~p"/staff/b/#{other}/products")
    assert has_element?(other_view, "#product-row-#{product.id}")

    assert has_element?(
             other_view,
             "td[data-label='External ID']",
             "Specified"
           )
  end

  test "branch editor cannot attach groups while saving a shared product", %{conn: conn} do
    own = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.read", "products.update"]))
    insert(:staff_branch, staff: staff, branch: own)
    product = insert(:product, name: "Old", price: 100)
    group = Repo.insert!(%Delivest.Net.ModifierGroup{name: "Size", min: 0, max: 1})
    Relations.create_relation(Repo, "Branch", own.id, "Product", product.id)
    Relations.create_relation(Repo, "Branch", other.id, "Product", product.id)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => own.id})

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{own}/products/#{product.id}/edit")

    lv
    |> form("#product-form",
      product: %{name: "Old", price: 100},
      modifier_group_ids: [group.id]
    )
    |> render_submit()

    assert has_element?(lv, "#product-save-error")
    assert Delivest.Net.Modifiers.group_ids(product.id) == []
    assert Repo.get!(Delivest.Net.Product, product.id).name == "Old"
  end

  test "a new product shows errors only after validation and submission", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/products/new")
    refute has_element?(view, "#product-error-summary")

    view |> form("#product-form", product: %{name: "", price: ""}) |> render_change()
    assert has_element?(view, "#product-error-summary a[href='#product_name']")
    assert has_element?(view, "#product-error-summary a[href='#product_price']")

    view |> form("#product-form", product: %{name: "", price: ""}) |> render_submit()
    assert has_element?(view, "#product-error-summary a[href='#product_name']")
    assert has_element?(view, "#product-error-summary a[href='#product_price']")
  end

  test "minimal creation requires a price, accepts zero, and starts unpublished", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/new")
    assert has_element?(lv, "#product-main-section")
    assert has_element?(lv, "#product-advanced-fields")
    lv |> element("#product-advanced-fields summary") |> render_click()
    assert has_element?(lv, "#product-advanced-fields[open]")

    assert has_element?(
             lv,
             "#product-form input[name='product[is_active]'][type='checkbox']:not(:checked)"
           )

    lv |> form("#product-form", product: %{name: "Free sample", price: ""}) |> render_submit()
    assert has_element?(lv, "#product-form [name='product[price]']")
    assert Delivest.Net.list_branch_products(branch.id) == []

    lv |> form("#product-form", product: %{name: "Free sample", price: "0"}) |> render_submit()
    assert %{price: 0, is_active: false} = Repo.get_by!(Delivest.Net.Product, name: "Free sample")

    {:ok, published, _} = live(conn, ~p"/staff/b/#{branch}/products/new")

    published
    |> form("#product-form", product: %{name: "Published", price: "1", is_active: true})
    |> render_submit()

    assert %{is_active: true} = Repo.get_by!(Delivest.Net.Product, name: "Published")
  end

  test "editing basic fields preserves category, rare fields, external ID and modifiers", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    category = insert(:category)
    Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    product =
      insert_branch_product(branch.id,
        name: "Old",
        category_id: category.id,
        price: 100,
        calories: 32.5,
        excise: :sugary_drink,
        slug: "old"
      )

    group = Repo.insert!(%Delivest.Net.ModifierGroup{name: "Size", min: 0, max: 1})
    {:ok, _} = Delivest.Net.Modifiers.attach(staff, product.id, [group.id])

    Repo.insert!(%Delivest.Net.ProductExternalId{
      entity_id: product.id,
      branch_id: branch.id,
      provider: "frontpad",
      external_id: "REMOTE-1"
    })

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/#{product.id}/edit")
    assert has_element?(lv, "#product-edit-page #product-dish-section")
    assert has_element?(lv, "#product-external-section")
    lv |> form("#product-form", product: %{name: "New", price: "100"}) |> render_submit()

    saved = Repo.get!(Delivest.Net.Product, product.id)
    assert saved.name == "New"
    assert saved.category_id == category.id
    assert saved.calories == 32.5
    assert saved.excise == :sugary_drink
    assert Delivest.Net.Modifiers.group_ids(product.id) == [group.id]

    assert Repo.get_by!(Delivest.Net.ProductExternalId, entity_id: product.id).external_id ==
             "REMOTE-1"
  end

  test "stale editor keeps a draft and cannot overwrite a newer product", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    product = insert_branch_product(branch.id, name: "Original", price: 100)
    path = ~p"/staff/b/#{branch}/products/#{product.id}/edit"

    {:ok, first, _} = live(conn, path)
    {:ok, second, _} = live(conn, path)

    first |> form("#product-form", product: %{name: "Saved first"}) |> render_submit()
    assert Repo.reload!(product).name == "Saved first"

    second |> form("#product-form", product: %{name: "Stale draft"}) |> render_submit()
    assert Repo.reload!(product).name == "Saved first"
    assert has_element?(second, "#product-save-error")
    assert has_element?(second, "#product-reload-latest")
    assert has_element?(second, "#product-form input[name='product[name]'][value='Stale draft']")

    second |> element("#product-reload-latest") |> render_click()
    assert has_element?(second, "#product-form input[name='product[name]'][value='Saved first']")
    refute has_element?(second, "#product-save-error")
  end

  test "external mapping changed after opening blocks a basic edit", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    product = insert_branch_product(branch.id, name: "Original")

    mapping =
      Repo.insert!(%Delivest.Net.ProductExternalId{
        entity_id: product.id,
        branch_id: branch.id,
        provider: "frontpad",
        external_id: "FIRST"
      })

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/#{product.id}/edit")
    Repo.update!(Ecto.Changeset.change(mapping, external_id: "SECOND"))
    lv |> form("#product-form", product: %{name: "Draft"}) |> render_submit()

    assert has_element?(lv, "#product-reload-latest")
    assert Repo.reload!(product).name == "Original"
    assert Repo.reload!(mapping).external_id == "SECOND"
  end

  test "read-only staff opens a full product card and returns to filtered list", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    product = insert_branch_product(branch.id, name: "Read only", calories: 44.0)
    list = ~p"/staff/b/#{branch}/products?search=Read"

    {:ok, lv, _} = live(conn, list)
    assert has_element?(lv, "#products a", "Read only")
    lv |> element("#products a", "Read only") |> render_click()
    show_url = assert_patch(lv)
    assert URI.parse(show_url).path == ~p"/staff/b/#{branch}/products/#{product.id}"
    assert has_element?(lv, "#product-details-sheet[data-open=true]", "Read only")
    assert has_element?(lv, "#product-details-content", "44.0")
    refute has_element?(lv, "#product-edit-link")
    refute has_element?(lv, "#product-form")
    assert has_element?(lv, "#product-back-to-list[href$='#product-row-#{product.id}']")
    lv |> element("#product-back-to-list") |> render_click()
    return_url = assert_patch(lv)

    assert return_url
           |> URI.parse()
           |> Map.fetch!(:query)
           |> URI.decode_query()
           |> Map.fetch!("search") == "Read"

    assert has_element?(lv, "#products a", "Read only")
    refute has_element?(lv, "#product-details-sheet")
  end

  test "CRM owned product rejects forged changes to name price and weight", %{conn: conn} do
    alias Delivest.Identity.Branch.BranchInfo
    alias Delivest.Integrations.Crm.BranchSettings
    alias Delivest.Integrations.Iiko

    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{
        enabled: true,
        provider: :iiko,
        menu_source: :crm,
        iiko: %Iiko.Settings{api_key: "test"}
      }
    })

    product = insert_branch_product(branch.id, name: "CRM name", price: 100, weight: 100)

    Repo.insert!(%Delivest.Net.ProductExternalId{
      entity_id: product.id,
      branch_id: branch.id,
      provider: "iiko",
      external_id: "CRM-1"
    })

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/#{product.id}/edit")
    assert has_element?(lv, "#product-crm-owner")

    lv
    |> element("#product-form")
    |> render_submit(%{"product" => %{"name" => "Forged", "price" => "100", "weight" => "100"}})

    assert has_element?(lv, "#product-save-error")
    assert Repo.reload!(product).name == "CRM name"
  end

  test "product editor keeps draft after write permission is revoked", %{conn: conn} do
    branch = insert(:branch)
    role = insert(:role, permissions: ["products.read", "products.update"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    product = insert_branch_product(branch.id, name: "Original")

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products/#{product.id}/edit")
    Repo.update!(Ecto.Changeset.change(role, permissions: ["products.read"]))
    lv |> form("#product-form", product: %{name: "Denied draft"}) |> render_submit()

    assert has_element?(lv, "#product-save-error")
    assert has_element?(lv, "#product-form input[name='product[name]'][value='Denied draft']")
    assert Repo.reload!(product).name == "Original"
  end

  describe "products management page" do
    test "external deletion of the last row on page two returns to page one", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      products = for n <- 1..21, do: insert_branch_product(branch.id, name: "Product #{n}")

      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/products?page=2&page_size=20")
      [last_id] = product_row_ids(view)
      last = Enum.find(products, &String.ends_with?(last_id, &1.id))

      Repo.update!(
        Ecto.Changeset.change(last, deleted_at: DateTime.utc_now() |> DateTime.truncate(:second))
      )

      send(view.pid, {:product_deleted, last})
      path = assert_patch(view)
      query = path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert query["page"] == "1"
      assert query["page_size"] == "20"
      assert length(product_row_ids(view)) == 20
    end

    test "legacy pagination in an editor URL preserves the editor route and filters", %{
      conn: conn
    } do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      product = insert_branch_product(branch.id, name: "Existing")
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:error, {:live_redirect, %{to: canonical}}} =
        live(
          conn,
          ~p"/staff/b/#{branch}/products/#{product.id}/edit?search=Missing&page=99&page_size=10"
        )

      assert URI.parse(canonical).path == ~p"/staff/b/#{branch}/products/#{product.id}/edit"
      query = canonical |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert query["search"] == "Missing"
      assert query["page_size"] == "20"
      assert query["page"] == "1"
    end

    test "renders the products page and filter controls with a selected branch", %{conn: conn} do
      branch = insert(:branch, name: "North Branch")
      admin_role = insert(:role, permissions: ["admin"])
      staff = insert(:staff, role: admin_role)

      conn =
        init_test_session(conn, %{
          "staff_id" => staff.id,
          "active_branch_id" => branch.id
        })

      {:ok, _lv, html} = live(conn, ~p"/staff/b/#{branch}/products")

      assert html =~ "Products"
      assert html =~ "Create Product"
      assert html =~ "All categories"
      assert html =~ "All statuses"
    end

    test "page links preserve search and sorting without accumulating filters", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      for n <- 1..21, do: insert_branch_product(branch.id, name: "Match #{n}", price: 100)
      insert_branch_product(branch.id, name: "Other")

      {:error, {:live_redirect, %{to: canonical}}} =
        live(conn, ~p"/staff/b/#{branch}/products?search=Match&page=1&page_size=10")

      assert canonical
             |> URI.parse()
             |> Map.fetch!(:query)
             |> URI.decode_query()
             |> Map.get("page_size") == "20"

      {:ok, lv, _html} = live(conn, canonical)

      first_page_ids = product_row_ids(lv)
      assert length(first_page_ids) == 20

      next_href =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[data-slot=pagination] a[rel='next']")
        |> LazyHTML.attribute("href")
        |> List.first()

      assert next_href
      query = next_href |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert query["search"] == "Match"
      refute String.contains?(next_href, "filters[")

      lv |> element("[data-slot=pagination] a[rel='next']") |> render_click()
      assert_patch(lv, next_href)
      assert length(product_row_ids(lv)) == 1
      assert product_row_ids(lv) -- first_page_ids == product_row_ids(lv)

      {:ok, reloaded, _html} = live(conn, next_href)
      assert product_row_ids(reloaded) == product_row_ids(lv)

      {:ok, back, _html} =
        live(conn, ~p"/staff/b/#{branch}/products?search=Match&page=1&page_size=20")

      assert product_row_ids(back) == first_page_ids

      lv |> element(~s(table thead th[data-column="name"] a)) |> render_click()
      first_sort_url = assert_patch(lv)
      assert String.contains?(first_sort_url, "order_by[]=name")
      assert String.contains?(first_sort_url, "order_directions[]=asc")
      assert length(product_row_ids(lv)) == 20
      assert product_first_name(lv) == "Match 1"

      lv |> element(~s(table thead th[data-column="name"] a)) |> render_click()
      second_sort_url = assert_patch(lv)
      assert String.contains?(second_sort_url, "order_directions[]=desc")
      assert length(product_row_ids(lv)) == 20
      assert product_first_name(lv) == "Match 9"
    end

    test "renders one local menu and page actions in main", %{
      conn: conn
    } do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products")

      actions = render(element(lv, ".staff-page-toolbar-actions"))

      assert has_element?(
               lv,
               "#staff-context-navigation #staff-section-navigation #product-section-tab-products[aria-current='page']"
             )

      assert Enum.count(
               LazyHTML.query(
                 LazyHTML.from_fragment(render(lv)),
                 "#staff-context-navigation #staff-section-navigation a"
               )
             ) == 6

      refute has_element?(lv, "#staff-header-context")
      assert has_element?(lv, "#staff-header-page-title", "Products")
      assert has_element?(lv, "#products-toolbar #products-filter")
      refute has_element?(lv, "#products-filter button[type='submit']")
      assert has_element?(lv, "#staff-header-page-actions #create-product")
      assert has_element?(lv, "#products-toolbar #product-more-actions")
      assert has_element?(lv, "main .staff-page-toolbar-actions")
      refute actions =~ ~s(id="copy-products-trigger")
      assert has_element?(lv, "#product-more-actions > summary", "More")
      assert has_element?(lv, "#product-more-actions #product-operations-link")
      refute has_element?(lv, "#product-select-page")
      assert has_element?(lv, "#product-more-actions #bulk-add-products")
      assert actions =~ ~s(id="product-operations-link")
      assert actions =~ ~s(id="bulk-add-products")
      assert has_element?(lv, "#staff-header-page-actions #create-product")
      assert has_element?(lv, "main #products-filter")
      refute has_element?(lv, "main #products-filter [role='tablist']")

      assert has_element?(
               lv,
               "#product-more-actions #products-columns[phx-hook='FoundationColumns']"
             )

      refute has_element?(lv, "#products-columns-actions")
      assert has_element?(lv, "#products-columns[data-min-one='true']")

      for key <- ~w(name column-2 price column-4 column-5 column-6 column-7) do
        assert has_element?(lv, "#products-table th[data-column='#{key}']")

        assert has_element?(
                 lv,
                 "#products-columns input.staff-checkbox[data-column='#{key}'][checked]:not([disabled])"
               )
      end

      for key <- ~w(column-8 column-9 column-10 inserted_at) do
        assert has_element?(
                 lv,
                 "#products-columns input.staff-checkbox[data-column='#{key}']:not([checked]):not([disabled])"
               )

        assert has_element?(lv, "#products-table th[data-column='#{key}']")
      end
    end

    test "filters products immediately when the search changes", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      matching = insert_branch_product(branch.id, name: "Маргарита")
      other = insert_branch_product(branch.id, name: "Пепперони")

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products")
      assert has_element?(lv, "#product-row-#{matching.id}")
      assert has_element?(lv, "#product-row-#{other.id}")

      lv |> form("#products-filter", %{search: "Маргарита"}) |> render_change()

      assert has_element?(lv, "#product-row-#{matching.id}")
      refute has_element?(lv, "#product-row-#{other.id}")
    end

    test "multiple selection is visible and clearing keeps the current page", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      product = insert_branch_product(branch.id, name: "Selectable product")
      hidden = insert_branch_product(branch.id, name: "Outside current result")

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products?search=Selectable")

      assert has_element?(lv, "#product-select-page")

      assert has_element?(lv, "#products input[form='product-selection'][value='#{product.id}']")
      refute has_element?(lv, "#products input[form='product-selection'][value='#{hidden.id}']")

      lv |> element("#product-select-page") |> render_click()
      assert has_element?(lv, "#products input[value='#{product.id}']:checked")

      render_hook(lv, "select_products", %{"ids" => [product.id, hidden.id]})
      refute has_element?(lv, "#product-selection-bar")
      render_hook(lv, "select_products", %{"ids" => [product.id]})
      assert has_element?(lv, "#product-selection-bar", "Selected 1 on this page")
      assert has_element?(lv, "#product-selection-bar-clear")
      render_hook(lv, "confirm_bulk_delete", %{})
      assert is_nil(Repo.reload!(product).deleted_at)
      assert has_element?(lv, "#product-selection-bar")
      render_hook(lv, "bulk_delete_click", %{})
      assert has_element?(lv, "#bulk-delete-products-modal [data-dialog-confirm]")

      lv |> element("#product-selection-bar-clear") |> render_click()
      refute has_element?(lv, "#product-selection-bar")
      refute has_element?(lv, "#bulk-delete-products-modal [data-dialog-confirm]")

      refute has_element?(lv, "#product-selection-bar")
      refute has_element?(lv, "#bulk-delete-products-modal [data-dialog-confirm]")
      assert has_element?(lv, "#products input[form='product-selection']:not(:checked)")
      render_hook(lv, "select_products", %{"ids" => %{"invalid" => product.id}})
      refute has_element?(lv, "#product-selection-bar")
    end

    test "bulk deletion requires an open confirmation and still deletes the selected page", %{
      conn: conn
    } do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      product = insert_branch_product(branch.id, name: "Delete with confirmation")
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products")
      render_hook(lv, "select_products", %{"ids" => [product.id]})

      render_hook(lv, "confirm_bulk_delete", %{})
      assert is_nil(Repo.reload!(product).deleted_at)

      lv
      |> element("#product-selection-bar button[phx-click='bulk_delete_click']")
      |> render_click()

      assert has_element?(lv, "#bulk-delete-products-modal [data-dialog-confirm]")
      render_hook(lv, "confirm_bulk_delete", %{})

      assert Repo.reload!(product).deleted_at
      refute has_element?(lv, "#product-selection-bar")
    end

    test "each product section selects one local entry", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      for {path, key, title, actions?} <- [
            {"", "products", "Products", true},
            {"/stops", "stops", "Stop list", true},
            {"/modifiers", "modifiers", "Modifiers", true},
            {"/tags", "tags", "Tags", true},
            {"/collections", "collections", "Collections", false},
            {"/suggested", "collections", "Recommended", true},
            {"/bulk", "products", "Bulk add products", true}
          ] do
        {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products" <> path)

        assert has_element?(
                 lv,
                 "#staff-context-navigation #staff-section-navigation #product-section-tab-#{key}[aria-current='page']"
               )

        for other <- ~w(products stops modifiers tags collections) do
          assert has_element?(
                   lv,
                   "#staff-context-navigation #staff-section-navigation #product-section-tab-#{other}"
                 )

          if other != key,
            do:
              refute(
                has_element?(
                  lv,
                  "#staff-context-navigation #staff-section-navigation #product-section-tab-#{other}[aria-current='page']"
                )
              )
        end

        assert has_element?(lv, "#staff-header-page-title", title)

        refute has_element?(lv, "#staff-header-context")

        if path == "", do: assert(has_element?(lv, "#staff-header-page-actions #create-product"))

        if path == "/stops",
          do: assert(has_element?(lv, "#staff-header-page-actions #stop-add-products"))

        if actions? do
          assert has_element?(
                   lv,
                   ":is(main .staff-page-toolbar-actions, main #staff-page-header-actions, #staff-header-page-actions) > *"
                 )
        else
          refute has_element?(lv, ".staff-page-toolbar-actions")
        end
      end
    end

    test "read-only sections show no write actions", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["products.read"]))
      insert(:staff_branch, staff: staff, branch: branch)
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, modifiers, _} = live(conn, ~p"/staff/b/#{branch}/products/modifiers")

      assert has_element?(
               modifiers,
               "#staff-context-navigation #staff-section-navigation [aria-current='page']"
             )

      refute has_element?(modifiers, ".staff-page-toolbar-actions > *")

      {:ok, tags, _} = live(conn, ~p"/staff/b/#{branch}/products/tags")

      assert has_element?(
               tags,
               "#staff-context-navigation #staff-section-navigation [aria-current='page']"
             )

      assert has_element?(tags, "#tags-toolbar .staff-columns-disclosure")
      assert has_element?(tags, "#product-tags-columns[phx-hook='FoundationColumns']")
      refute has_element?(tags, "#tags-toolbar .staff-page-toolbar-actions > a")
      refute has_element?(tags, "#tags-toolbar .staff-page-toolbar-actions > button")
      refute has_element?(tags, "#tags-toolbar a[href$='/tags/new']")
    end

    test "read-only staff sees product operations but no create actions", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["products.read"]))
      insert(:staff_branch, staff: staff, branch: branch)
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products")

      actions = render(element(lv, ".staff-page-toolbar-actions"))
      assert has_element?(lv, "#product-more-actions #product-operations-link")
      refute has_element?(lv, "#product-select-page")
      refute has_element?(lv, "#products input[form='product-selection']")
      assert actions =~ ~s(id="product-operations-link")
      refute actions =~ ~s(id="copy-products-trigger")
      refute actions =~ ~s(id="bulk-add-products")
      refute actions =~ ~s(id="create-product")
    end

    test "row menu keeps edit query and confirms deletion of the chosen product", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      product = insert_branch_product(branch.id, name: "Menu target")

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products?search=Menu")
      edit = "#product-edit-#{product.id}"
      delete = "#product-delete-#{product.id}"

      assert has_element?(
               lv,
               "#product-row-more-#{product.id}[popovertarget='product-row-actions-#{product.id}']"
             )

      assert has_element?(lv, "#{edit}[aria-label='Edit Menu target']")
      assert has_element?(lv, "#{delete}[aria-label='Delete Menu target']")
      assert has_element?(lv, "#{delete}.staff-button-danger[phx-click='delete_click']")

      lv |> element(edit) |> render_click()
      {edit_url, _flash} = assert_redirect(lv)
      assert URI.parse(edit_url).path == ~p"/staff/b/#{branch}/products/#{product.id}/edit"

      assert edit_url
             |> URI.parse()
             |> Map.fetch!(:query)
             |> URI.decode_query()
             |> Map.get("search") == "Menu"

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products?search=Menu")
      lv |> element(delete) |> render_click()
      assert has_element?(lv, "#delete-product-modal", "Menu target")

      lv
      |> element("#delete-product-modal .staff-dialog-footer button.staff-button-danger")
      |> render_click()

      assert Repo.reload!(product).deleted_at != nil
    end

    test "read-only product rows do not expose edit or delete actions", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["products.read"]))
      insert(:staff_branch, staff: staff, branch: branch)
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      product = insert_branch_product(branch.id, name: "Read only")

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/products")
      refute has_element?(lv, "#product-row-more-#{product.id}")
      assert has_element?(lv, "#products a", "Read only")
    end
  end

  defp product_row_ids(lv) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("tbody#products tr[id]")
    |> LazyHTML.attribute("id")
  end

  defp product_first_name(lv) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(tbody#products tr:first-child td[data-column="name"]))
    |> LazyHTML.text()
    |> String.trim()
  end

  test "uploaded image goes to the product form", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, media} =
      Delivest.Media.create_file(%{
        "bucket" => "delivest",
        "key" => "product/x.jpg",
        "original_name" => "x.jpg",
        "mime_type" => "image/jpeg",
        "size" => 1,
        "context" => "product",
        "is_private" => false,
        "owner_id" => staff.id
      })

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/products/new")
    send(lv.pid, {DelivestWeb.StudioLive.MediaUploadComponent, {:saved, [{:ok, media}]}})

    _ = render(lv)
    assert render(lv) =~ "Change Image"

    matching_jobs =
      Enum.filter(Oban.Testing.all_enqueued(Delivest.Repo, []), fn job ->
        job.worker == "Delivest.Media.Workers.ThumbnailWorker" and
          job.args["file_id"] == media.id
      end)

    assert length(matching_jobs) == 1
  end

  test "tags are picked from the configured tags and can be cleared", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    hit = Delivest.Repo.get_by!(Delivest.Net.ProductTag, name: "Хит")
    spicy = Delivest.Repo.get_by!(Delivest.Net.ProductTag, name: "Острое")

    {:ok, lv, html} = live(conn, ~p"/staff/b/#{branch}/products/new")
    assert html =~ "Острое"

    lv
    |> form("#product-form", product: %{name: "Том ям", price: 450, tags: ["", spicy.id, hit.id]})
    |> render_submit()

    {:ok, {[product], _meta}} =
      Delivest.Net.Products.list_staff_products_for_branch(staff, branch.id)

    assert Enum.sort(product.tags) == Enum.sort([hit.id, spicy.id])

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/products/#{product.id}/edit")
    lv |> form("#product-form", product: %{tags: [""]}) |> render_submit()

    assert %{tags: []} = Delivest.Net.Products.get_product(product.id)
  end

  test "modifier groups are attached to the product", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    group = Delivest.Repo.insert!(%Delivest.Net.ModifierGroup{name: "Размер", min: 1, max: 1})

    {:ok, lv, html} = live(conn, ~p"/staff/b/#{branch}/products/new")
    assert html =~ "Размер"

    lv
    |> form("#product-form",
      product: %{name: "Пицца", price: 450},
      modifier_group_ids: ["", group.id]
    )
    |> render_submit()

    {:ok, {[product], _meta}} =
      Delivest.Net.Products.list_staff_products_for_branch(staff, branch.id)

    assert Delivest.Net.Modifiers.group_ids(product.id) == [group.id]
  end

  test "nutrition and excise are saved with the product", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/products/new")

    lv
    |> form("#product-form",
      product: %{
        name: "Морс",
        price: 120,
        calories: "45.5",
        proteins: "0",
        fats: "0",
        carbohydrates: "11.2",
        excise: "sugary_drink"
      }
    )
    |> render_submit()

    {:ok, {[product], _meta}} =
      Delivest.Net.Products.list_staff_products_for_branch(staff, branch.id)

    assert %{calories: 45.5, proteins: +0.0, carbohydrates: 11.2, excise: :sugary_drink} =
             Delivest.Net.Products.get_product(product.id)
  end

  describe "copying products" do
    setup %{conn: conn} do
      branch = insert(:branch, name: "Source")
      target = insert(:branch, name: "Target")
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

      conn =
        init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      %{conn: conn, branch: branch, target: target}
    end

    test "copies the selected products", %{conn: conn, branch: branch, target: target} do
      chosen =
        insert_branch_product(branch.id,
          name: "Chosen",
          measure_unit: :ml,
          calories: 40.0,
          excise: :sugary_drink
        )

      insert_branch_product(branch.id, name: "Skipped")

      {:ok, lv, _html} =
        live(conn, ~p"/staff/b/#{branch}/products/operations?#{[ids: [chosen.id]]}")

      lv |> form("#copy-preview-form", %{"target_branch_id" => target.id}) |> render_submit()
      assert has_element?(lv, "#operations-preview")
      lv |> form("#operations-apply-form") |> render_submit()

      assert has_element?(lv, "#operations-result")
      assert [copy_id] = Delivest.Relations.list_target_ids("Branch", target.id, "Product")

      assert %{measure_unit: :ml, calories: 40.0, excise: :sugary_drink} =
               Delivest.Net.Products.get_product(copy_id)
    end

    test "copies every product of the branch", %{conn: conn, branch: branch, target: target} do
      insert_branch_product(branch.id, name: "One")
      insert_branch_product(branch.id, name: "Two")

      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/products/operations")
      lv |> form("#copy-preview-form", %{"target_branch_id" => target.id}) |> render_submit()
      lv |> form("#operations-apply-form") |> render_submit()

      assert length(Delivest.Relations.list_target_ids("Branch", target.id, "Product")) == 2
    end
  end

  describe "stop list" do
    setup %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      %{conn: conn, branch: branch}
    end

    test "staff stops a product for today and lifts it", %{conn: conn, branch: branch} do
      soup = insert_branch_product(branch.id, name: "Soup")
      insert_branch_product(branch.id, name: "Tea")
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/products")

      assert has_element?(
               lv,
               "#product-stop-#{soup.id} .product-stop-trigger[data-stopped=false]",
               "Available"
             )

      lv
      |> element("#product-stop-#{soup.id} button[phx-value-period=today]")
      |> render_click()

      assert has_element?(
               lv,
               "#product-stop-#{soup.id} .product-stop-trigger[data-stopped=true]",
               "In stop list"
             )

      assert Delivest.Net.Stops.stopped?(branch.id, soup.id)

      lv |> element("#product-stop-#{soup.id} button[phx-click=resume]") |> render_click()

      assert has_element?(
               lv,
               "#product-stop-#{soup.id} .product-stop-trigger[data-stopped=false]",
               "Available"
             )

      refute Delivest.Net.Stops.stopped?(branch.id, soup.id)
    end

    test "the stop list filter shows only stopped products", %{conn: conn, branch: branch} do
      soup = insert_branch_product(branch.id, name: "Soup")
      insert_branch_product(branch.id, name: "Kompot")
      {:ok, _} = Delivest.Net.Stops.replace_external(branch.id, :frontpad, [soup.id])

      {:ok, _lv, html} = live(conn, ~p"/staff/b/#{branch}/products?stopped=true")

      assert html =~ "Soup"
      refute html =~ "Kompot"
      assert html =~ "Stop in Frontpad"
    end
  end
end
