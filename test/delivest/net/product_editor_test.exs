defmodule Delivest.Net.ProductEditorTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Identity.Branch
  alias Delivest.Net.{Combos, ModifierGroup, Modifiers, ProductEditor, Products}
  alias Delivest.Relations

  setup do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    product = insert_branch_product(branch.id)
    %{branch: branch, staff: staff, product: product}
  end

  test "an actor can save a draft without a socket and the second draft conflicts", ctx do
    snapshot = ProductEditor.snapshot(ctx.product, ctx.branch.id)
    initial = input(%{name: "First draft"})

    assert {:ok, %{name: "First draft"}} =
             ProductEditor.save(ctx.staff, ctx.branch.id, snapshot, initial)

    assert {:error, :conflict} =
             ProductEditor.save(
               ctx.staff,
               ctx.branch.id,
               snapshot,
               input(%{name: "Second draft"})
             )

    assert Repo.reload!(ctx.product).name == "First draft"
  end

  test "a draft conflicts when another branch becomes an owner", ctx do
    snapshot = ProductEditor.snapshot(ctx.product, ctx.branch.id)
    other = insert(:branch)
    assert {:ok, _} = Relations.attach(Repo, other.id, :product, ctx.product.id)

    assert {:error, :conflict} =
             ProductEditor.save(ctx.staff, ctx.branch.id, snapshot, input(%{name: "Stale draft"}))

    assert Repo.reload!(ctx.product).name == ctx.product.name
    assert Relations.member?(other.id, :product, ctx.product.id)
  end

  test "failure writing the last combo group rolls back fields, existing links and earlier groups",
       ctx do
    {:ok, category} =
      Delivest.Net.create_category(ctx.staff, ctx.branch.id, %{
        "name" => "Dishes",
        "is_active" => true
      })

    dish = insert_branch_product(ctx.branch.id, category_id: category.id)

    long_name =
      insert_branch_product(ctx.branch.id,
        category_id: category.id,
        name: String.duplicate("x", 101)
      )

    {:ok, old_group} = Repo.insert(%ModifierGroup{name: "Original modifier"})
    {:ok, _} = Modifiers.attach(ctx.staff, ctx.product.id, [old_group.id])
    version = Repo.reload!(ctx.branch).catalog_version
    snapshot = ProductEditor.snapshot(ctx.product, ctx.branch.id)
    Products.subscribe_branch(ctx.branch.id)
    Delivest.Audit.subscribe()

    fields = %{name: "Draft combo", is_combo: true}
    groups = [combo_group("First group", dish.id), combo_group("Last group", long_name.id)]
    assert {long_name.name, long_name.id} in Combos.options(ctx.branch.id, ctx.product.id)

    assert {:error, changeset} =
             ProductEditor.save(
               ctx.staff,
               ctx.branch.id,
               snapshot,
               input(fields, combo_groups: groups)
             )

    assert errors_on(changeset).is_combo == ["has invalid groups or options"]
    assert Repo.reload!(ctx.product).name == ctx.product.name
    refute Repo.reload!(ctx.product).is_combo
    assert Modifiers.group_ids(ctx.product.id) == [old_group.id]
    refute Repo.exists?(from(g in ModifierGroup, where: g.name in ["First group", "Last group"]))
    assert Repo.reload!(ctx.branch).catalog_version == version
    refute_received {:product_updated, _}
    refute_received :catalog_changed
    product_id = ctx.product.id
    refute_received {:audit_event, %{subject_id: ^product_id}}

    assert {:ok, product} =
             ProductEditor.save(
               ctx.staff,
               ctx.branch.id,
               snapshot,
               input(fields, combo_groups: [hd(groups)])
             )

    assert product.is_combo
    assert [%{name: "First group"}] = Combos.load(product.id)
    assert Repo.get!(Branch, ctx.branch.id).catalog_version > version
  end

  test "missing modifier groups are returned as field errors", ctx do
    snapshot = ProductEditor.snapshot(ctx.product, ctx.branch.id)
    fields = input(%{name: "Draft"}, modifier_group_ids: [Ecto.UUID.generate()])
    assert {:error, changeset} = ProductEditor.save(ctx.staff, ctx.branch.id, snapshot, fields)
    assert errors_on(changeset).modifier_group_ids == ["contain an unavailable group"]
    assert Repo.reload!(ctx.product).name == ctx.product.name
  end

  defp input(attrs, opts \\ []) do
    %{
      attrs: attrs,
      modifier_group_ids: Keyword.get(opts, :modifier_group_ids, []),
      combo_groups: Keyword.get(opts, :combo_groups, [])
    }
  end

  defp combo_group(name, id),
    do: %{name: name, required: true, options: [%{component_product_id: id, price: "0"}]}
end
