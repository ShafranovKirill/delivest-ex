defmodule Delivest.Net.MenuImport do
  import Ecto.Query

  alias Delivest.{Audit, Identity, Repo}
  alias Delivest.Net.{Catalogs, Category, Modifier, ModifierGroup, Product, ProductExternalId}
  alias Delivest.Net.ProductModifierGroup
  alias Delivest.Net.SharedOwnership
  alias Delivest.Relations

  @type menu :: %{categories: [map()], products: [map()]}

  def diff(branch_id, provider, %{products: products}) do
    linked = linked(branch_id, provider, "product")

    ours =
      Repo.all(
        from(p in Product,
          where:
            p.id in ^Map.values(linked) and
              p.id in subquery(Relations.branch_targets_query("Product", [branch_id])) and
              is_nil(p.deleted_at)
        )
      )
      |> Map.new(&{&1.id, &1})

    compare(products, linked, ours)
  end

  defp compare(products, linked, ours) do
    seen = MapSet.new(products, & &1.external_id)

    {added, changed} =
      Enum.reduce(products, {[], []}, fn product, {added, changed} ->
        case linked |> Map.get(product.external_id) |> then(&Map.get(ours, &1)) do
          nil ->
            {[product | added], changed}

          %Product{} = our ->
            case changes(our, product) do
              [] -> {added, changed}
              fields -> {added, [%{product: product, ours: our, fields: fields} | changed]}
            end
        end
      end)

    hidden =
      linked
      |> Enum.reject(fn {external_id, _id} -> MapSet.member?(seen, external_id) end)
      |> Enum.map(fn {_external_id, id} -> Map.get(ours, id) end)
      |> Enum.filter(&match?(%Product{is_active: true, deleted_at: nil}, &1))

    %{added: Enum.reverse(added), changed: Enum.reverse(changed), hidden: hidden}
  end

  def apply(staff, branch_id, provider, %{categories: categories, products: products}) do
    provider = to_string(provider)

    Repo.transaction(fn ->
      product_links = linked(branch_id, provider, "product")
      category_links = linked(branch_id, provider, "category")
      product_ids = Enum.flat_map(products, &List.wrap(product_links[&1.external_id]))
      category_ids = Enum.flat_map(categories, &List.wrap(category_links[&1.external_id]))

      # The disappearance list and updates must use the same locked product rows.
      ours =
        Repo.all(
          from p in Product,
            where: p.id in ^Map.values(product_links),
            order_by: p.id,
            lock: "FOR UPDATE"
        )
        |> Map.new(&{&1.id, &1})

      unless Enum.all?(product_ids, &match?(%Product{deleted_at: nil}, ours[&1])),
        do: Repo.rollback(:forbidden)

      dependencies = lock_modifier_branches(branch_id, provider, products)
      SharedOwnership.lock!(Category, category_ids)
      plan = compare(products, product_links, ours)
      hidden_ids = Enum.map(plan.hidden, & &1.id)
      product_owners = owners!("Product", product_ids ++ hidden_ids, branch_id)
      category_owners = owners!("Category", category_ids, branch_id)
      updated = branch_union(product_owners, product_ids)
      hidden = branch_union(product_owners, hidden_ids)
      renamed = branch_union(category_owners, category_ids)
      affected = Enum.uniq([branch_id | updated ++ hidden ++ renamed ++ dependencies])
      SharedOwnership.lock_branches!(affected)

      if product_links != linked(branch_id, provider, "product") or
           category_links != linked(branch_id, provider, "category"),
         do: Repo.rollback(:catalog_conflict)

      staff = Identity.fresh_staff(staff)
      new_categories? = Enum.any?(categories, &(not Map.has_key?(category_links, &1.external_id)))

      permissions = [
        {"products.create", if(plan.added != [], do: [branch_id], else: [])},
        {"products.update", updated},
        {"products.delete", hidden},
        {"categories.create", if(new_categories?, do: [branch_id], else: [])},
        {"categories.update", renamed}
      ]

      authorize_import!(staff, permissions, products)

      category_map =
        categories
        |> Enum.with_index()
        |> Map.new(fn {category, index} ->
          id =
            upsert_category(
              staff,
              branch_id,
              provider,
              category,
              index,
              category_links[category.external_id]
            )

          {category.external_id, id}
        end)

      Enum.each(products, fn product ->
        product_id = product_links[product.external_id]
        category_id = category_map[product[:category]]

        if product_id && category_id && ours[product_id].category_id != category_id do
          branches = Map.get(category_owners, category_id, [branch_id])

          unless Enum.all?(product_owners[product_id], &(&1 in branches)),
            do: Repo.rollback(:forbidden)
        end

        id = upsert_product(staff, branch_id, provider, product, product_links, category_map)
        Enum.each(Enum.with_index(product.groups), &upsert_group(branch_id, provider, id, &1))
      end)

      if hidden_ids != [],
        do:
          Repo.update_all(from(p in Product, where: p.id in ^hidden_ids), set: [is_active: false])

      Catalogs.bump_versions(affected)

      summary = %{
        added: length(plan.added),
        changed: length(plan.changed),
        hidden: length(hidden_ids)
      }

      branch = Repo.get!(Delivest.Identity.Branch, branch_id)

      case Audit.record(staff, "menu.imported", branch, metadata: summary, publish: false) do
        {:ok, event} ->
          Repo.after_commit(
            {:audit_event, event.id},
            event,
            fn _, latest -> latest end,
            &Audit.publish/1
          )

        {:error, reason} ->
          Repo.rollback(reason)
      end

      {summary, affected, staff}
    end)
    |> case do
      {:ok, {summary, affected, _actor}} ->
        Catalogs.invalidate_menu_caches(affected)

        Repo.after_commit(:menu_import_offers, MapSet.new(affected), &MapSet.union/2, fn ids ->
          Enum.each(ids, &invalidate_offers/1)
        end)

        {:ok, summary}

      error ->
        error
    end
  end

  defp authorize_import!(staff, permissions, products) do
    required = Enum.reject(permissions, fn {_, ids} -> ids == [] end)

    allowed? =
      Enum.all?(required, fn {permission, ids} ->
        SharedOwnership.authorize(staff, permission, ids) == :ok
      end)

    global? = Enum.any?(products, &(&1.groups != []))

    if required == [] or not allowed? or
         (global? and not Identity.can?(staff, "catalog.global.manage")),
       do: Repo.rollback(:forbidden)
  end

  defp owners!(_type, [], _branch_id), do: %{}

  defp owners!(type, ids, branch_id) do
    owners = SharedOwnership.branches_by_id(type, ids)

    unless Enum.all?(owners, fn {_, branches} -> branch_id in branches end),
      do: Repo.rollback(:forbidden)

    owners
  end

  defp branch_union(owners, ids), do: ids |> Enum.flat_map(&Map.fetch!(owners, &1)) |> Enum.uniq()

  defp lock_modifier_branches(branch_id, provider, products) do
    groups = Enum.flat_map(products, & &1.groups)

    if groups == [] do
      []
    else
      group_links = linked(branch_id, provider, "modifier_group")
      modifier_links = linked(branch_id, provider, "modifier")

      group_ids =
        groups |> Enum.map(&Map.get(group_links, &1.external_id)) |> Enum.reject(&is_nil/1)

      modifier_ids =
        for group <- groups,
            modifier <- group.modifiers,
            id = Map.get(modifier_links, modifier.external_id),
            not is_nil(id),
            do: id

      group_ids = Enum.uniq(group_ids ++ modifier_groups(modifier_ids))
      Catalogs.lock_modifier_groups(group_ids)

      if not Enum.all?(modifier_groups(modifier_ids), &(&1 in group_ids)),
        do: Repo.rollback(:catalog_conflict)

      Catalogs.branches_using_modifier_groups(group_ids)
    end
  end

  defp modifier_groups([]), do: []

  defp modifier_groups(ids),
    do: Repo.all(from m in Modifier, where: m.id in ^ids, select: m.group_id)

  defp changes(%Product{} = our, product) do
    [
      {:name, our.name, product.name},
      {:price, our.price, product.price},
      {:weight, our.weight, product[:weight]},
      {:is_active, our.is_active, true}
    ]
    |> Enum.reject(fn {_field, ours, theirs} -> is_nil(theirs) or ours == theirs end)
    |> Enum.map(&elem(&1, 0))
  end

  defp attach_to_branch(staff, branch_id, type, id) do
    key =
      case type do
        "Category" -> :branch_categories
        "Product" -> :branch_products
      end

    case Relations.command(Relations.Context.creator(Repo, staff, branch_id, id), %{
           key: key,
           from: branch_id,
           to: id,
           action: {:attach, :preserve}
         }) do
      {:ok, _} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp upsert_category(staff, branch_id, provider, category, index, category_id) do
    case category_id do
      nil ->
        created =
          Repo.insert!(
            Category.changeset(%Category{is_active: true}, %{
              name: category.name,
              order: index * 1.0
            })
          )

        attach_to_branch(staff, branch_id, "Category", created.id)

        link(branch_id, provider, "category", created.id, category.external_id)
        created.id

      id ->
        Repo.update_all(from(c in Category, where: c.id == ^id), set: [name: category.name])
        id
    end
  end

  defp upsert_product(staff, branch_id, provider, product, linked, category_ids) do
    attrs =
      %{
        name: product.name,
        price: product.price,
        weight: product[:weight],
        is_active: true,
        category_id: Map.get(category_ids, product[:category])
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    case Map.get(linked, product.external_id) do
      nil ->
        created =
          %Product{}
          |> Product.changeset(Map.put(attrs, :slug, slug(product)))
          |> Repo.insert!()

        attach_to_branch(staff, branch_id, "Product", created.id)

        link(branch_id, provider, "product", created.id, product.external_id)
        created.id

      id ->
        Product |> Repo.get!(id) |> Product.changeset(attrs) |> Repo.update!()
        id
    end
  end

  defp upsert_group(branch_id, provider, product_id, {group, position}) do
    attrs = %{
      name: group.name,
      min: group[:min] || 0,
      max: max(group[:max] || 1, group[:min] || 0),
      is_size: group[:size] || false,
      is_active: true
    }

    group_id =
      case linked(branch_id, provider, "modifier_group") |> Map.get(group.external_id) do
        nil ->
          created = %ModifierGroup{} |> ModifierGroup.changeset(attrs) |> Repo.insert!()
          link(branch_id, provider, "modifier_group", created.id, group.external_id)
          created.id

        id ->
          ModifierGroup |> Repo.get!(id) |> ModifierGroup.changeset(attrs) |> Repo.update!()
          id
      end

    modifiers = linked(branch_id, provider, "modifier")

    group.modifiers
    |> Enum.with_index()
    |> Enum.each(fn {modifier, index} ->
      attrs = %{name: modifier.name, price: modifier.price, position: index, is_active: true}

      case Map.get(modifiers, modifier.external_id) do
        nil ->
          created =
            %Modifier{group_id: group_id}
            |> Modifier.changeset(Map.put(attrs, :is_default, modifier[:default] || false))
            |> Repo.insert!()

          link(branch_id, provider, "modifier", created.id, modifier.external_id)

        id ->
          Modifier |> Repo.get!(id) |> Modifier.changeset(attrs) |> Repo.update!()
      end
    end)

    Repo.insert!(
      %ProductModifierGroup{product_id: product_id, group_id: group_id, position: position},
      on_conflict: {:replace, [:position]},
      conflict_target: [:product_id, :group_id]
    )
  end

  defp linked(branch_id, provider, type) do
    Repo.all(
      from(e in ProductExternalId,
        where: e.entity_type == ^type and e.branch_id == ^branch_id,
        where: e.provider == ^to_string(provider),
        select: {e.external_id, e.entity_id}
      )
    )
    |> Map.new()
  end

  defp link(branch_id, provider, type, entity_id, external_id) do
    Repo.insert!(%ProductExternalId{
      entity_type: type,
      entity_id: entity_id,
      branch_id: branch_id,
      provider: provider,
      external_id: to_string(external_id)
    })
  end

  defp slug(product),
    do: "#{product.name}-#{product.external_id |> to_string() |> String.slice(0, 8)}"

  defp invalidate_offers(branch_id) do
    Cachex.del(:promo_cache, branch_id)
    Cachex.del(:stock_cache, branch_id)
  end
end
