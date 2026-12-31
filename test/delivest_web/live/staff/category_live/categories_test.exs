defmodule DelivestWeb.Staff.CategoryLive.CategoriesTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.{Net, Relations, Repo}

  setup %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    category = insert(:category, name: "Pizza", order: 1.0)
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    %{conn: conn, branch: branch, category: category}
  end

  defp branch_product(branch, attrs) do
    product = insert(:product, attrs)
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    product
  end

  test "drag in the products panel changes the menu order", %{
    conn: conn,
    branch: branch,
    category: category
  } do
    a = branch_product(branch, %{name: "Margherita", category_id: category.id, order: 1.0})
    b = branch_product(branch, %{name: "Pepperoni", category_id: category.id, order: 2.0})
    c = branch_product(branch, %{name: "Hawaii", category_id: category.id, order: 3.0})

    {:ok, lv, html} = live(conn, ~p"/staff/b/#{branch}/categories/#{category.id}/products")

    assert html =~ "Margherita"
    assert html =~ "Hawaii"

    lv
    |> element("#category-products-#{category.id}")
    |> render_hook("reorder_product", %{
      "id" => c.id,
      "above_id" => nil,
      "below_id" => a.id
    })

    assert Enum.map(Net.list_category_products(branch.id, category.id), & &1.id) ==
             [c.id, a.id, b.id]
  end

  test "keyboard drag handles move the selected category and product", %{
    conn: conn,
    branch: branch,
    category: category
  } do
    other = insert(:category, name: "Burgers", order: category.order + 1.0)
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", other.id)
    first = branch_product(branch, %{name: "Margherita", category_id: category.id, order: 1.0})
    second = branch_product(branch, %{name: "Hawaii", category_id: category.id, order: 2.0})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/categories")

    assert has_element?(
             lv,
             "#category-row-#{category.id} > td:first-child[data-column=reorder] #drag-category-#{category.id}.drag-handle[data-move-event=move_category]"
           )

    lv
    |> element("#categories-list")
    |> render_hook("move_category", %{"id" => category.id, "direction" => "down"})

    assert Enum.map(Net.list_branch_categories(branch.id), & &1.id) == [other.id, category.id]

    {:ok, products, _} = live(conn, ~p"/staff/b/#{branch}/categories/#{category.id}/products")

    assert has_element?(
             products,
             "#ordered-product-#{first.id} > td:first-child[data-column=reorder] #drag-product-#{first.id}.drag-handle[data-move-event=move_product]"
           )

    products
    |> element("#category-products-#{category.id}")
    |> render_hook("move_product", %{"id" => second.id, "direction" => "up"})

    assert Enum.map(Net.list_category_products(branch.id, category.id), & &1.id) == [
             second.id,
             first.id
           ]
  end

  test "single rows do not show a reorder column", %{
    conn: conn,
    branch: branch,
    category: category
  } do
    product = branch_product(branch, %{name: "Margherita", category_id: category.id})

    {:ok, categories, _} = live(conn, ~p"/staff/b/#{branch}/categories")
    refute has_element?(categories, "#categories-list-table th[data-column=reorder]")
    refute has_element?(categories, "#category-row-#{category.id} td[data-column=reorder]")

    {:ok, products, _} = live(conn, ~p"/staff/b/#{branch}/categories/#{category.id}/products")

    refute has_element?(
             products,
             "#category-products-#{category.id}-table th[data-column=reorder]"
           )

    refute has_element?(products, "#ordered-product-#{product.id} td[data-column=reorder]")
  end

  test "products of another category cannot be reordered from the panel", %{
    conn: conn,
    branch: branch,
    category: category
  } do
    other = insert(:category)
    foreign = branch_product(branch, %{name: "Cola", category_id: other.id, order: 1.0})
    branch_product(branch, %{name: "Margherita", category_id: category.id, order: 1.0})

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/categories/#{category.id}/products")

    lv
    |> element("#category-products-#{category.id}")
    |> render_hook("reorder_product", %{
      "id" => foreign.id,
      "above_id" => Ecto.UUID.generate(),
      "below_id" => nil
    })

    assert Repo.reload!(foreign).order == 1.0
  end

  test "foreign category id cannot open or change a branch category", %{
    conn: conn,
    branch: branch
  } do
    other_branch = insert(:branch)
    foreign = insert(:category, name: "Foreign")
    {:ok, _} = Relations.create_relation(Repo, "Branch", other_branch.id, "Category", foreign.id)

    assert {:error, {:live_redirect, %{to: target}}} =
             live(conn, ~p"/staff/b/#{branch}/categories/#{foreign.id}/edit")

    assert target == ~p"/staff/b/#{branch}/categories"
    assert Repo.reload!(foreign).name == "Foreign"
  end

  test "category editor keeps draft when write permission is revoked", %{conn: conn} do
    branch = insert(:branch)
    role = insert(:role, permissions: ["categories.read", "categories.update"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)
    category = insert(:category, name: "Original")
    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/categories/#{category.id}/edit")
    Repo.update!(Ecto.Changeset.change(role, permissions: ["categories.read"]))
    lv |> form("#category-form", category: %{name: "Denied draft"}) |> render_submit()

    assert has_element?(lv, ~s(#category-form input[name="category[name]"][value="Denied draft"]))
    assert Repo.reload!(category).name == "Original"
  end
end
