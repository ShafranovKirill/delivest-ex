defmodule Delivest.Net.CategoriesTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Net.Categories
  alias Delivest.Net.Category
  alias Delivest.Net.Product
  alias Delivest.Repo
  alias Delivest.Relations

  defp staff_with_permissions(permissions) do
    role = insert(:role, permissions: permissions)
    insert(:staff, role: role)
  end

  describe "list_category_for_branch/2" do
    test "does not preload a product belonging only to another branch" do
      branch = insert(:branch)
      other = insert(:branch)
      category = insert(:category)
      product = insert(:product, category: category, is_active: true)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
      Relations.create_relation(Repo, "Branch", other.id, "Product", product.id)

      assert [%{products: []}] = Categories.list_category_for_branch(branch.id)
    end

    test "returns active categories ordered by order field for a branch" do
      branch = insert(:branch)
      cat1 = insert(:category, name: "First", order: 2.0, is_active: true)
      cat2 = insert(:category, name: "Second", order: 1.0, is_active: true)
      inactive_cat = insert(:category, name: "Inactive", order: 0.5, is_active: false)

      Relations.create_relation(Repo, "Branch", branch.id, "Category", cat1.id)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", cat2.id)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", inactive_cat.id)

      result = Categories.list_category_for_branch(branch.id)

      assert length(result) == 2
      assert Enum.map(result, & &1.id) == [cat2.id, cat1.id]
    end
  end

  describe "list_staff_categories_for_branch/3" do
    test "returns all categories (including inactive) if staff has permission" do
      staff = staff_with_permissions(["categories.read"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      cat1 = insert(:category, order: 1.0, is_active: true)
      cat2 = insert(:category, order: 2.0, is_active: false)

      Relations.create_relation(Repo, "Branch", branch.id, "Category", cat1.id)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", cat2.id)

      result = Categories.list_staff_categories_for_branch(staff, branch.id)
      assert is_list(result)
      assert length(result) == 2
    end

    test "returns {:error, :forbidden} if staff lacks permission" do
      staff = staff_with_permissions(["some.other.permission"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:error, :forbidden} = Categories.list_staff_categories_for_branch(staff, branch.id)
    end
  end

  describe "get_category/2" do
    test "returns {:ok, category} when category exists" do
      category = insert(:category)
      assert {:ok, fetched} = Categories.get_category(category.id)
      assert fetched.id == category.id
    end

    test "returns {:error, :not_found} when category does not exist" do
      non_existent_id = Ecto.UUID.generate()
      assert {:error, :not_found} = Categories.get_category(non_existent_id)
    end
  end

  describe "create_category/3" do
    test "successfully creates category, calculates order and links to branch if permitted" do
      staff = staff_with_permissions(["categories.create"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      existing_cat = insert(:category, order: 1.0)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", existing_cat.id)

      attrs = %{"name" => "New Category", "is_active" => true}

      assert {:ok, %Category{} = created} = Categories.create_category(staff, branch.id, attrs)
      assert created.name == "New Category"
      assert created.order == 2.0

      target_ids = Relations.list_target_ids("Branch", branch.id, "Category")
      assert created.id in target_ids
    end

    test "returns {:error, :forbidden} if staff lacks permission" do
      staff = staff_with_permissions([])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:error, :forbidden} =
               Categories.create_category(staff, branch.id, %{"name" => "Test"})
    end

    test "returns validation errors on invalid attributes" do
      staff = staff_with_permissions(["categories.create"])
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)

      assert {:error, changeset} = Categories.create_category(staff, branch.id, %{"name" => nil})
      assert "can't be blank" in errors_on(changeset).name
    end
  end

  describe "update_category/3" do
    test "one branch editor cannot mutate a shared category" do
      staff = staff_with_permissions(["categories.update", "categories.delete"])
      category = insert(:category)
      own = insert(:branch)
      other = insert(:branch)
      insert(:staff_branch, staff: staff, branch: own)
      Relations.create_relation(Repo, "Branch", own.id, "Category", category.id)
      Relations.create_relation(Repo, "Branch", other.id, "Category", category.id)

      assert {:error, :forbidden} = Categories.update_category(staff, category, %{"name" => "X"})

      assert {:error, :forbidden} =
               Categories.update_category_order(staff, category, own.id, {nil, nil})

      assert {:error, :forbidden} = Categories.delete_category(staff, category)
      assert Repo.get!(Category, category.id).name == category.name
    end

    test "shared category update refreshes both branch menus" do
      staff = staff_with_permissions(["categories.update"])
      category = insert(:category, name: "Old", is_active: true)
      branches = for _ <- 1..2, do: insert(:branch)

      Enum.each(branches, fn branch ->
        insert(:staff_branch, staff: staff, branch: branch)
        Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

        assert {:ok, [%{id: id, name: "Old"}]} =
                 Delivest.Storefront.get_menu_for_branch(branch.id)

        assert id == category.id
      end)

      assert {:ok, _} = Categories.update_category(staff, category, %{"name" => "New"})

      Enum.each(branches, fn branch ->
        assert {:ok, [%{id: id, name: "New"}]} =
                 Delivest.Storefront.get_menu_for_branch(branch.id)

        assert id == category.id
      end)
    end

    test "successfully updates category if permitted and invalidates cache" do
      staff = staff_with_permissions(["categories.update"])
      category = insert(:category, name: "Old Name")
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

      assert {:ok, updated} =
               Categories.update_category(staff, category, %{"name" => "Updated Name"})

      assert updated.name == "Updated Name"
    end

    test "returns {:error, :forbidden} if staff lacks permission" do
      staff = staff_with_permissions([])
      category = insert(:category)

      assert {:error, :forbidden} =
               Categories.update_category(staff, category, %{"name" => "Test"})
    end
  end

  describe "delete_category/2" do
    test "successfully deletes category if permitted" do
      staff = staff_with_permissions(["categories.delete"])
      category = insert(:category)
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

      assert {:ok, deleted} = Categories.delete_category(staff, category)
      assert {:error, :not_found} = Categories.get_category(deleted.id)
      refute Relations.related?("Branch", branch.id, "Category", category.id)
    end

    test "requires product update rights for every owner affected by the category FK" do
      category_owner = insert(:branch)
      product_owner = insert(:branch)
      category = insert(:category)
      product = insert(:product, category: category)

      {:ok, _} =
        Relations.create_relation(Repo, "Branch", category_owner.id, "Category", category.id)

      {:ok, _} =
        Relations.create_relation(Repo, "Branch", product_owner.id, "Product", product.id)

      staff = staff_with_permissions(["categories.delete", "products.update"])
      insert(:staff_branch, staff: staff, branch: category_owner)

      assert {:error, :forbidden} = Categories.delete_category(staff, category)
      assert Repo.get!(Product, product.id).category_id == category.id
      assert Relations.related?("Branch", category_owner.id, "Category", category.id)

      insert(:staff_branch, staff: staff, branch: product_owner)
      assert {:ok, _} = Categories.delete_category(staff, category)
      assert is_nil(Repo.get!(Product, product.id).category_id)
      refute Relations.related?("Branch", category_owner.id, "Category", category.id)
      assert Relations.related?("Branch", product_owner.id, "Product", product.id)
    end

    test "returns {:error, :forbidden} if staff lacks permission" do
      staff = staff_with_permissions([])
      category = insert(:category)

      assert {:error, :forbidden} = Categories.delete_category(staff, category)
    end
  end

  test "stale edits and revoked rights cannot overwrite a category or inject an order" do
    staff = staff_with_permissions(["categories.update"])
    branch = insert(:branch)
    insert(:staff_branch, staff: staff, branch: branch)
    category = linked_category(branch, 3.0)

    assert {:ok, updated} =
             Categories.update_category(staff, category, %{"name" => "Fresh", "order" => 55})

    assert updated.order == 3.0
    assert {:error, :conflict} = Categories.update_category(staff, category, %{name: "Stale"})
    staff.role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} =
             Categories.update_category_order(staff, updated, branch.id, {nil, nil})

    assert Repo.reload!(category).name == "Fresh"
  end

  defp linked_category(branch, order) do
    category = insert(:category, order: order)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    category
  end

  describe "update_category_order/4" do
    test "calculates new order based on above and below orders correctly" do
      staff = staff_with_permissions(["categories.update"])
      category = insert(:category, order: 1.0)
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

      above = linked_category(branch, 1.0)
      below = linked_category(branch, 3.0)
      foreign = linked_category(insert(:branch), 1.0)

      assert {:error, :stale} =
               Categories.update_category_order(
                 staff,
                 category,
                 branch.id,
                 {foreign.id, below.id}
               )

      assert {:error, :stale} =
               Categories.update_category_order(staff, category, branch.id, {nil, below.id})

      assert {:ok, updated} =
               Categories.update_category_order(staff, category, branch.id, {above.id, below.id})

      assert updated.order == 2.0
    end

    test "calculates order when above_order is nil" do
      staff = staff_with_permissions(["categories.update"])
      category = insert(:category)
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

      assert {:ok, updated} =
               Categories.update_category_order(
                 staff,
                 category,
                 branch.id,
                 {nil, linked_category(branch, 4.0).id}
               )

      assert updated.order == 2.0
    end

    test "calculates order when below_order is nil" do
      staff = staff_with_permissions(["categories.update"])
      category = insert(:category)
      branch = insert(:branch)
      insert(:staff_branch, staff: staff, branch: branch)
      Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

      assert {:ok, updated} =
               Categories.update_category_order(
                 staff,
                 category,
                 branch.id,
                 {linked_category(branch, 5.0).id, nil}
               )

      assert updated.order == 6.0
    end

    test "returns {:error, :forbidden} if staff lacks permission" do
      staff = staff_with_permissions([])
      category = insert(:category)

      assert {:error, :forbidden} =
               Categories.update_category_order(staff, category, insert(:branch).id, {nil, nil})
    end
  end
end
