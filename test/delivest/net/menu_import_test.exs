defmodule Delivest.Net.MenuImportTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Integrations.Iiko.Menu
  alias Delivest.Net.{MenuImport, Modifiers, Product}
  alias Delivest.{Relations, Repo}
  alias Delivest.Identity.Branch

  defp nomenclature(pizza_price) do
    %{
      "groups" => [
        %{"id" => "g-pizza", "name" => "Пицца"},
        %{"id" => "g-mods", "name" => "Добавки", "isGroupModifier" => true}
      ],
      "sizes" => [%{"id" => "s-30", "name" => "30 см"}, %{"id" => "s-40", "name" => "40 см"}],
      "products" => [
        %{
          "id" => "p-pizza",
          "name" => "Маргарита",
          "type" => "Dish",
          "parentGroup" => "g-pizza",
          "weight" => 0.45,
          "sizePrices" => [
            %{"sizeId" => "s-30", "price" => %{"currentPrice" => pizza_price}},
            %{"sizeId" => "s-40", "price" => %{"currentPrice" => pizza_price + 200}}
          ],
          "groupModifiers" => [
            %{
              "id" => "g-mods",
              "minAmount" => 0,
              "maxAmount" => 2,
              "childModifiers" => [%{"id" => "m-cheese"}]
            }
          ]
        },
        %{
          "id" => "m-cheese",
          "name" => "Сыр",
          "type" => "Modifier",
          "sizePrices" => [%{"price" => %{"currentPrice" => 60}}]
        },
        %{"id" => "g-mods", "name" => "Добавки", "type" => "Modifier"},
        %{
          "id" => "p-tea",
          "name" => "Чай",
          "type" => "Good",
          "sizePrices" => [%{"price" => %{"currentPrice" => 100}}]
        }
      ]
    }
  end

  test "the iiko menu is imported, updated and hides what disappeared" do
    branch = insert(:branch)
    staff = insert(:staff, role: build(:role, permissions: ["admin"]))
    menu = Menu.parse(nomenclature(500))

    assert %{added: [_, _], changed: [], hidden: []} = MenuImport.diff(branch.id, :iiko, menu)
    assert {:ok, %{added: 2}} = MenuImport.apply(staff, branch.id, :iiko, menu)

    pizza = Repo.get_by!(Product, name: "Маргарита")
    assert pizza.price == 50_000
    assert pizza.weight == 450
    assert pizza.category_id

    {:ok, link} =
      Relations.create_relation(Repo, "Branch", branch.id, "Product", pizza.id, %{
        "source" => "retained"
      })

    assert {:ok, _} = MenuImport.apply(staff, branch.id, :iiko, menu)
    assert Repo.reload!(link).payload == %{"source" => "retained"}

    [size, mods] =
      Modifiers.for_products([pizza.id])[pizza.id] |> Enum.sort_by(& &1.is_size, :desc)

    assert size.is_size
    assert Enum.map(size.modifiers, & &1.price) |> Enum.sort() == [0, 20_000]
    assert [%{name: "Сыр", price: 6_000}] = mods.modifiers

    assert %{added: [], changed: [], hidden: []} = MenuImport.diff(branch.id, :iiko, menu)

    changed = Menu.parse(nomenclature(550))
    changed = %{changed | products: Enum.reject(changed.products, &(&1.name == "Чай"))}

    assert %{changed: [%{fields: [:price]}], hidden: [%Product{name: "Чай"}]} =
             MenuImport.diff(branch.id, :iiko, changed)

    assert {:ok, %{changed: 1, hidden: 1}} = MenuImport.apply(staff, branch.id, :iiko, changed)
    assert %Product{is_active: false} = Repo.get_by!(Product, name: "Чай")
    assert Repo.reload!(pizza).price == 55_000
  end

  test "products from a crm menu are owned by the crm" do
    alias Delivest.Identity.Branch.BranchInfo
    alias Delivest.Integrations.{Crm, Iiko}
    alias Delivest.Integrations.Crm.BranchSettings

    branch = insert(:branch)
    staff = insert(:staff, role: build(:role, permissions: ["admin"]))

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{
        enabled: true,
        provider: :iiko,
        menu_source: :crm,
        iiko: %Iiko.Settings{api_key: "k"}
      }
    })

    {:ok, _summary} = MenuImport.apply(staff, branch.id, :iiko, Menu.parse(nomenclature(500)))
    pizza = Repo.get_by!(Product, name: "Маргарита")

    assert Crm.menu_owner(branch.id, pizza.id) == "iiko"
    assert Crm.menu_owner(branch.id, insert(:product).id) == nil
  end

  test "create-only actor cannot import updates or hide products" do
    branch = insert(:branch)
    admin = insert(:staff, role: build(:role, permissions: ["admin"]))
    actor = insert(:staff, role: insert(:role, permissions: ["products.create"]))
    insert(:staff_branch, staff: actor, branch: branch)
    menu = Menu.parse(nomenclature(500))

    assert {:ok, _} = MenuImport.apply(admin, branch.id, :iiko, menu)
    pizza = Repo.get_by!(Product, name: "Маргарита")
    changed = Menu.parse(nomenclature(550))
    changed = %{changed | products: Enum.reject(changed.products, &(&1.name == "Чай"))}

    assert {:error, :forbidden} = MenuImport.apply(actor, branch.id, :iiko, changed)
    assert Repo.reload!(pizza).price == 50_000
    assert Repo.get_by!(Product, name: "Чай").is_active
  end

  test "a previously authorized importer cannot repeat after revocation" do
    branch = insert(:branch)
    role = insert(:role, permissions: ["admin"])
    staff = insert(:staff, role: role)
    initial = Menu.parse(nomenclature(500))

    assert {:ok, _} = MenuImport.apply(staff, branch.id, :iiko, initial)
    pizza = Repo.get_by!(Product, name: "Маргарита")
    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} =
             MenuImport.apply(staff, branch.id, :iiko, Menu.parse(nomenclature(550)))

    assert Repo.reload!(pizza).price == 50_000
  end

  test "shared import requires every owner and invalidates both branches" do
    a = insert(:branch)
    b = insert(:branch)
    admin = insert(:staff, role: build(:role, permissions: ["admin"]))
    initial = Menu.parse(nomenclature(500))
    assert {:ok, _} = MenuImport.apply(admin, a.id, :iiko, initial)
    pizza = Repo.get_by!(Product, name: "Маргарита")
    Relations.create_relation(Repo, "Branch", b.id, "Product", pizza.id)
    Relations.create_relation(Repo, "Branch", b.id, "Category", pizza.category_id)

    permissions =
      ~w(products.create products.update products.delete categories.create categories.update catalog.global.manage)

    editor = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: editor, branch: a)
    changed = Menu.parse(nomenclature(550))
    before_b = Repo.get!(Branch, b.id).catalog_version

    assert {:error, :forbidden} = MenuImport.apply(editor, a.id, :iiko, changed)
    assert Repo.reload!(pizza).price == 50_000
    assert Repo.get!(Branch, b.id).catalog_version == before_b

    assert {:ok, _} = MenuImport.apply(admin, a.id, :iiko, changed)
    assert Repo.reload!(pizza).price == 55_000
    assert Repo.get!(Branch, b.id).catalog_version > before_b
  end

  test "a stale external ID cannot write a product or category after detachment" do
    staff = insert(:staff, role: build(:role, permissions: ["admin"]))
    branch = insert(:branch)
    other = insert(:branch)
    assert {:ok, _} = MenuImport.apply(staff, branch.id, :iiko, Menu.parse(nomenclature(500)))
    pizza = Repo.get_by!(Product, name: "Маргарита")
    changed = Menu.parse(nomenclature(550))

    for {type, id} <- [{"Category", pizza.category_id}, {"Product", pizza.id}] do
      {:ok, _} = Relations.create_relation(Repo, "Branch", other.id, type, id)
      assert {1, _} = Relations.delete_relation("Branch", branch.id, type, id)
      before = Repo.reload!(branch).catalog_version
      assert {:error, :forbidden} = MenuImport.apply(staff, branch.id, :iiko, changed)
      assert Repo.reload!(branch).catalog_version == before
      assert Repo.reload!(pizza).price == 50_000

      if type == "Product" do
        assert %{changed: [], added: [%{name: "Маргарита"}]} =
                 MenuImport.diff(branch.id, :iiko, changed)
      end

      {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, type, id)
    end
  end

  test "nested menu import cannot clear caches before commit" do
    staff = insert(:staff, role: build(:role, permissions: ["admin"]))
    branch = insert(:branch)
    Cachex.put(:stock_cache, branch.id, [:before])
    on_exit(fn -> Cachex.del(:stock_cache, branch.id) end)

    assert {:error, :undo} =
             Repo.transaction(fn ->
               assert {:ok, _} =
                        MenuImport.apply(staff, branch.id, :iiko, Menu.parse(nomenclature(500)))

               Repo.rollback(:undo)
             end)

    assert {:ok, [:before]} = Cachex.get(:stock_cache, branch.id)
    assert Relations.list_target_ids("Branch", branch.id, "Product") == []
  end

  test "an imported modifier updates the catalogs using its shared group" do
    source = insert(:branch)
    linked = insert(:branch)
    unrelated = insert(:branch)
    staff = insert(:staff, role: build(:role, permissions: ["admin"]))

    menu = nomenclature(500)
    assert {:ok, _} = MenuImport.apply(staff, source.id, :iiko, Menu.parse(menu))

    pizza = Repo.get_by!(Product, name: "Маргарита")
    group = Enum.find(Modifiers.for_products([pizza.id])[pizza.id], &(&1.name == "Добавки"))
    product = insert_branch_product(linked.id)
    assert {:ok, _} = Modifiers.attach(staff, product.id, [group.id])
    before = Repo.reload!(linked).catalog_version
    unrelated_version = Repo.reload!(unrelated).catalog_version

    changed =
      update_in(menu, ["products"], fn products ->
        Enum.map(products, fn
          %{"id" => "m-cheese"} = modifier -> %{modifier | "name" => "Сыр моцарелла"}
          other -> other
        end)
      end)

    assert {:ok, _} = MenuImport.apply(staff, source.id, :iiko, Menu.parse(changed))

    assert [%{modifiers: [%{name: "Сыр моцарелла"}]}] =
             Modifiers.for_products([product.id])[product.id]

    assert Repo.reload!(linked).catalog_version == before + 1
    assert Repo.reload!(unrelated).catalog_version == unrelated_version
  end

  test "modifier attachment on a shared product requires access to every owner" do
    a = insert(:branch)
    b = insert(:branch)
    product = insert_branch_product(a.id)
    {:ok, _} = Relations.attach(Repo, b.id, :product, product.id)
    group = Repo.insert!(%Delivest.Net.ModifierGroup{name: "Shared group"})
    editor = insert(:staff, role: insert(:role, permissions: ["products.update"]))
    insert(:staff_branch, staff: editor, branch: a)

    assert {:error, :forbidden} = Modifiers.attach(editor, product.id, [group.id])
    assert Modifiers.for_products([product.id]) == %{}
  end
end
