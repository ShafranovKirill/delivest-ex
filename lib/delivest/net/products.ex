defmodule Delivest.Net.Products do
  import Ecto.Query

  alias Delivest.Net.{
    BranchScope,
    Catalogs,
    Category,
    Neighbors,
    Product,
    ProductCrmIds,
    SharedOwnership
  }

  alias Delivest.{Repo, Identity, Relations}
  alias Delivest.Audit

  def list_staff_products_for_branch(staff, branch_id, params \\ %{}, opts \\ []) do
    staff = Identity.fresh_staff(staff)

    if Identity.authorize(staff, "products.read", branch_id) == :ok do
      Product
      |> where([p], p.id in subquery(Relations.branch_membership_query("Product", branch_id)))
      |> where([p], is_nil(p.deleted_at))
      |> only_ids(Keyword.get(opts, :only_ids))
      |> maybe_preload_branch_query(opts, branch_id)
      |> run_staff_product_page(params, branch_id)
    else
      {:error, :forbidden}
    end
  end

  defp run_staff_product_page(query, params, branch_id) do
    case Flop.validate(params, for: Product) do
      {:ok, flop} ->
        query =
          if Enum.any?(flop.filters || [], &(&1.field == :category_id)) do
            where(
              query,
              [p],
              p.category_id in subquery(Relations.branch_targets_query("Category", [branch_id]))
            )
          else
            query
          end

        {:ok, Flop.run(query, stable_product_order(flop), for: Product)}

      {:error, meta} ->
        {:error, meta}
    end
  end

  defp stable_product_order(%Flop{order_by: fields} = flop) when fields in [nil, []], do: flop

  defp stable_product_order(%Flop{order_by: fields} = flop) do
    if :id in fields do
      flop
    else
      directions = flop.order_directions || []
      padded_directions = Enum.map(0..(length(fields) - 1), &Enum.at(directions, &1, :asc))

      %{flop | order_by: fields ++ [:id], order_directions: padded_directions ++ [:asc]}
    end
  end

  @doc false
  def lock_product(id) do
    Product
    |> where([p], p.id == ^id and is_nil(p.deleted_at))
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  @doc false
  def lock_active_branch_products(branch_id) do
    unless Relations.uuid(branch_id) == {:ok, branch_id}, do: Repo.rollback(:forbidden)

    active_branch_products(branch_id)
    |> lock("FOR UPDATE OF p0")
    |> Repo.all()
  end

  def active_branch_product_ids(branch_id) do
    active_branch_products(branch_id) |> select([p], p.id) |> Repo.all()
  end

  defp active_branch_products(branch_id) do
    Product
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> where([p], is_nil(p.deleted_at) and p.is_active == true)
    |> order_by([p], p.id)
  end

  def list_branch_products(branch_id, opts \\ []) do
    Product
    |> where(
      [p],
      p.id in subquery(Relations.branch_membership_query("Product", branch_id)) and
        is_nil(p.deleted_at) and p.is_active == true
    )
    |> order_by([p], asc: p.name)
    |> maybe_preload_branch_query(opts, branch_id)
    |> Repo.all()
  end

  def list_products_by_ids(ids, opts \\ []) when is_list(ids) do
    if ids == [] do
      %{}
    else
      Product
      |> where([p], p.id in ^ids)
      |> where([p], is_nil(p.deleted_at))
      |> where([p], p.is_active == true)
      |> maybe_preload_query(opts)
      |> Repo.all()
      |> Map.new(fn product -> {product.id, product} end)
    end
  end

  def list_branch_products_by_ids(branch_id, ids, opts \\ [])

  def list_branch_products_by_ids(_branch_id, [], _opts), do: %{}

  def list_branch_products_by_ids(branch_id, ids, opts) when is_list(ids) do
    Product
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> where([p], p.id in ^ids and is_nil(p.deleted_at) and p.is_active == true)
    |> maybe_preload_branch_query(opts, branch_id)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def list_branch_menu_products_by_ids(_branch_id, []), do: %{}

  def list_branch_menu_products_by_ids(branch_id, ids) when is_list(ids) do
    Product
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> join(:inner, [p], c in Category, on: c.id == p.category_id)
    |> join(:inner, [_p, _r, c], cr in subquery(Relations.edges("Category")),
      on: cr.to_id == c.id and cr.from_id == ^branch_id
    )
    |> where(
      [p, _r, c],
      p.id in ^ids and p.is_active and is_nil(p.deleted_at) and c.is_active
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  # Cart rows must remain visible after a product is deactivated or soft-deleted.
  # The branch join also prevents showing another branch's product metadata.
  def list_branch_cart_products_by_ids(branch_id, ids, opts \\ [])

  def list_branch_cart_products_by_ids(_branch_id, [], _opts), do: %{}

  def list_branch_cart_products_by_ids(branch_id, ids, opts) when is_list(ids) do
    Product
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> where([p], p.id in ^ids)
    |> maybe_preload_branch_query(opts, branch_id)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def list_branch_products_by_refs(branch_id, ids, slugs) do
    Product
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> where(
      [p],
      (p.id in ^ids or p.slug in ^slugs) and is_nil(p.deleted_at) and p.is_active == true
    )
    |> preload(^BranchScope.preloads(Product, branch_id, [:category, :media]))
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def product_available_in_branch?(product_id, nil),
    do: product_id |> available_query() |> Repo.exists?()

  def product_available_in_branch?(product_id, branch_id) do
    product_id
    |> available_query()
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> Repo.exists?()
  end

  defp available_query(product_id) do
    from(p in Product,
      where: p.id == ^product_id and p.is_active == true and is_nil(p.deleted_at)
    )
  end

  def get_product(id, opts \\ []) do
    Product
    |> where([p], is_nil(p.deleted_at))
    |> maybe_preload_query(opts)
    |> Repo.get(id)
  end

  def create_product(staff, branch_id, attrs) do
    result =
      Catalogs.audit_transaction(
        fn -> persist_create(staff, branch_id, attrs) end,
        staff,
        "product.created",
        branch_id: branch_id
      )

    with {:ok, product} <- result, do: publish_created(branch_id, product)
    result
  end

  @doc false
  def persist_create(staff, branch_id, attrs) do
    Repo.transaction(fn ->
      lock_tag_changes(attrs)
      changeset = Product.changeset(%Product{}, Map.drop(attrs, [:deleted_at, "deleted_at"]))
      check_category!(changeset, [branch_id])
      SharedOwnership.lock_branches!([branch_id])

      with :ok <- Identity.authorize(Identity.fresh_staff(staff), "products.create", branch_id),
           {:ok, product} <-
             changeset
             |> ProductCrmIds.put(branch_id)
             |> put_slug()
             |> put_order()
             |> Repo.insert(),
           {:ok, _} <-
             Relations.command(Relations.Context.creator(Repo, staff, branch_id, product.id), %{
               key: :branch_products,
               from: branch_id,
               to: product.id,
               action: {:attach, :preserve}
             }) do
        Catalogs.bump_versions([branch_id])
        product
      else
        {:error, reason} -> Repo.rollback(ProductCrmIds.lift_errors(reason))
      end
    end)
  end

  defp check_category!(changeset, owners) do
    if category_id = Ecto.Changeset.get_change(changeset, :category_id) do
      SharedOwnership.lock!(Category, [category_id])
      category_owners = SharedOwnership.branches("Category", category_id)

      unless owners != [] and Enum.all?(owners, &(&1 in category_owners)),
        do: Repo.rollback(:forbidden)
    end
  end

  def import_products(staff, branch_id, rows) do
    staff = Identity.fresh_staff(staff)

    if Relations.uuid(branch_id) == {:ok, branch_id} and
         Delivest.Features.enabled?("product_import", {:branch, branch_id}) and
         Identity.authorize(staff, "products.create", branch_id) == :ok do
      Repo.transaction(fn ->
        Catalogs.lock_tag_membership(:assign)

        # Lock only existing targets. Retained edges can outlive deleted categories.
        query = import_categories_query(branch_id, rows)
        locked = query |> lock("FOR UPDATE") |> Repo.all()
        SharedOwnership.lock_branches!([branch_id])
        if locked != Repo.all(query), do: Repo.rollback(:conflict)

        staff = Identity.fresh_staff(staff)

        unless Identity.authorize(staff, "products.create", branch_id) == :ok,
          do: Repo.rollback(:forbidden)

        {products, categories} =
          Enum.map_reduce(rows, %{}, &import_row(staff, branch_id, &1, &2))

        Delivest.Net.Catalogs.bump_versions([branch_id])
        invalidate_menu_cache(branch_id)

        for {_, {:created, category}} <- categories,
            do: record_import!(staff, "category.created", category, branch_id)

        for product <- products, do: record_import!(staff, "product.created", product, branch_id)
        Enum.each(products, &publish_created(branch_id, &1))
        {products, categories}
      end)
      |> case do
        {:ok, {products, _categories}} ->
          {:ok, products}

        error ->
          error
      end
    else
      {:error, :forbidden}
    end
  end

  defp record_import!(staff, action, subject, branch_id) do
    case Audit.record(staff, action, subject, branch_id: branch_id, publish: false) do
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
  end

  defp import_categories_query(branch_id, rows) do
    names = for %{"category" => name} <- rows, is_binary(name), uniq: true, do: String.trim(name)

    ids = Relations.branch_membership_query("Category", branch_id)

    from c in Category,
      where: c.id in subquery(ids),
      where:
        fragment(
          "lower(?) IN (SELECT lower(n) FROM unnest(?::text[]) AS names(n))",
          c.name,
          type(^names, {:array, :string})
        ),
      order_by: c.id,
      select: c.id
  end

  defp import_row(staff, branch_id, row, categories) do
    {category_id, categories} = import_category(staff, branch_id, row["category"], categories)
    attrs = row |> Map.drop(["category", "deleted_at"]) |> Map.put("category_id", category_id)

    with {:ok, product} <-
           %Product{}
           |> Product.changeset(attrs)
           |> ProductCrmIds.put(branch_id)
           |> put_slug()
           |> put_order()
           |> Repo.insert(),
         {:ok, _relation} <-
           Relations.command(Relations.Context.creator(Repo, staff, branch_id, product.id), %{
             key: :branch_products,
             from: branch_id,
             to: product.id,
             action: {:attach, :preserve}
           }) do
      {product, categories}
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp import_category(_staff, _branch_id, name, categories) when name in [nil, ""],
    do: {nil, categories}

  defp import_category(staff, branch_id, name, categories) do
    key = String.downcase(name)

    case Map.fetch(categories, key) do
      {:ok, {_, category}} ->
        {category.id, categories}

      :error ->
        case Delivest.Net.Categories.import_category(staff, branch_id, name) do
          {:ok, nil} ->
            {nil, categories}

          {status, category} when status in [:ok, :created] ->
            {category.id, Map.put(categories, key, {status, category})}

          {:error, reason} ->
            Repo.rollback(reason)
        end
    end
  end

  def update_product(staff, %Product{} = product, attrs) do
    result =
      Catalogs.audit_transaction(
        fn ->
          case persist_update(staff, product, attrs) do
            {:ok, {updated, branch_ids}} ->
              publish_updated(branch_ids, updated)
              {:ok, updated}

            error ->
              error
          end
        end,
        staff,
        "product.updated"
      )

    result
  end

  @doc "Atomically accepts a fresh CRM price for a product owned only by the selected branch."
  def accept_crm_price(staff, branch_id, product_id, external_id, price) do
    Repo.transaction(fn ->
      unless Relations.uuid(product_id) == {:ok, product_id},
        do: Repo.rollback(:product_not_found)

      product = lock_product(product_id)
      SharedOwnership.lock_branches!([branch_id])
      staff = Identity.fresh_staff(staff)

      with :ok <- Identity.authorize(staff, "products.update", branch_id),
           :ok <- Identity.authorize(staff, "integrations.read", branch_id),
           %Product{} <- product,
           [^branch_id] <- SharedOwnership.branches("Product", product_id),
           {:mapping, ^external_id} <-
             {:mapping, ProductCrmIds.by_product([product_id], :frontpad, branch_id)[product_id]} do
        if product.price == price do
          {:unchanged, product}
        else
          with {:ok, updated} <- product |> Product.changeset(%{price: price}) |> Repo.update(),
               :ok <- Delivest.Net.Catalogs.bump_versions([branch_id]),
               {:ok, event} <-
                 Audit.record(staff, "product.updated", updated,
                   branch_id: branch_id,
                   publish: false
                 ) do
            {:updated, updated, event}
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end
      else
        nil ->
          Repo.rollback(:product_not_found)

        owners when is_list(owners) ->
          Repo.rollback(if(branch_id in owners, do: :shared_product, else: :forbidden))

        {:mapping, _id} ->
          Repo.rollback(:mapping_changed)

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {:unchanged, _product}} ->
        {:ok, :unchanged}

      {:ok, {:updated, updated, event}} ->
        Repo.after_commit(
          {:audit_event, event.id},
          event,
          fn _, latest -> latest end,
          &Audit.publish/1
        )

        notify_product_changed(branch_id, updated)
        {:ok, updated}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def notify_product_changed(branch_id, product) do
    invalidate_menu_cache(branch_id)

    Repo.after_commit(
      {:product_updated, branch_id, product.id},
      product,
      fn _, latest -> latest end,
      fn product ->
        broadcast_change(branch_id, {:product_updated, product})
      end
    )
  end

  @doc false
  def publish_created(branch_id, product) do
    invalidate_menu_cache(branch_id)

    Repo.after_commit(
      {:product_created, branch_id, product.id},
      product,
      fn _, latest -> latest end,
      fn product ->
        broadcast_change(branch_id, {:product_created, product})
      end
    )
  end

  @doc false
  def publish_updated(branch_ids, product), do: publish_updates([{product, branch_ids}])

  @doc false
  def publish_updates(updates) do
    updates |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq() |> invalidate_menu_caches()

    for {product, branch_ids} <- updates, branch_id <- branch_ids do
      Repo.after_commit(
        {:product_updated, branch_id, product.id},
        product,
        fn _, latest -> latest end,
        fn product ->
          broadcast_change(branch_id, {:product_updated, product})
        end
      )
    end

    :ok
  end

  @doc false
  def persist_update(staff, %Product{} = product, attrs, opts \\ []) do
    Repo.transaction(fn ->
      lock_tag_changes(attrs)
      {current, owners} = SharedOwnership.current!(product)
      attrs = Map.drop(attrs, ["deleted_at", :deleted_at])
      changeset = current |> Repo.preload(:external_ids) |> Product.changeset(attrs)
      check_category!(changeset, owners)
      SharedOwnership.lock_branches!(owners)
      staff = Identity.fresh_staff(staff)

      case update_locked(staff, changeset, owners, attrs, opts) do
        {:ok, result} -> result
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp update_locked(staff, changeset, branch_ids, attrs, opts) do
    crm_branch_id = Map.get(attrs, "branch_id") || Map.get(attrs, :branch_id)
    crm_ids? = Map.has_key?(attrs, "crm_ids") || Map.has_key?(attrs, :crm_ids)

    shared_change? =
      Keyword.get(opts, :shared_change, false) or
        Enum.any?(Map.keys(changeset.changes), &(&1 != :crm_ids))

    crm_branch_id = crm_branch_id || if(length(branch_ids) == 1, do: hd(branch_ids))

    crm_allowed? =
      not crm_ids? or
        (crm_branch_id in branch_ids and
           Identity.authorize(staff, "products.update", crm_branch_id) == :ok)

    shared_allowed? =
      (crm_ids? and not shared_change?) or
        SharedOwnership.authorize(staff, "products.update", branch_ids) == :ok

    if (is_nil(crm_branch_id) or crm_branch_id in branch_ids) and crm_allowed? and shared_allowed? do
      affected_branch_ids =
        if shared_change? or not crm_ids?, do: branch_ids, else: [crm_branch_id]

      changeset
      |> maybe_put_crm_ids(crm_branch_id)
      |> then(&if(shared_change?, do: &1 |> put_slug() |> put_order(), else: &1))
      |> Repo.update()
      |> case do
        {:ok, updated_product} ->
          Catalogs.bump_versions(affected_branch_ids)
          {:ok, {updated_product, affected_branch_ids}}

        {:error, changeset} ->
          {:error, ProductCrmIds.lift_errors(changeset)}
      end
    else
      {:error, :forbidden}
    end
  end

  defp lock_tag_changes(attrs) do
    if Map.has_key?(attrs, :tags) or Map.has_key?(attrs, "tags"),
      do: Catalogs.lock_tag_membership(:assign),
      else: :ok
  end

  def get_branch_product_by_slug(branch_id, slug) when is_binary(slug) do
    Product
    |> where(
      [p],
      p.slug == ^slug and
        p.id in subquery(Relations.branch_membership_query("Product", branch_id))
    )
    |> where([p], is_nil(p.deleted_at) and p.is_active == true)
    |> Repo.one()
  end

  def list_branch_products_by_slugs(_branch_id, []), do: %{}

  def list_branch_products_by_slugs(branch_id, slugs) when is_list(slugs) do
    Product
    |> join(:inner, [p], r in subquery(Relations.edges("Product")),
      on: r.to_id == p.id and r.from_id == ^branch_id
    )
    |> where([p], p.slug in ^slugs and is_nil(p.deleted_at) and p.is_active == true)
    |> preload(:media)
    |> Repo.all()
    |> Map.new(&{&1.slug, &1})
  end

  def list_product_options_for_branch(branch_id) do
    Product
    |> where(
      [p],
      p.id in subquery(Relations.branch_membership_query("Product", branch_id)) and
        is_nil(p.deleted_at)
    )
    |> order_by([p], asc: p.name)
    |> select([p], {p.name, p.id})
    |> Repo.all()
  end

  defp put_slug(changeset) do
    case Ecto.Changeset.get_field(changeset, :slug) do
      slug when is_binary(slug) and slug != "" ->
        changeset

      _ ->
        base = Delivest.Slug.slugify(Ecto.Changeset.get_field(changeset, :name)) || "product"
        own_id = changeset.data.id

        Ecto.Changeset.put_change(
          changeset,
          :slug,
          Delivest.Slug.unique(base, &slug_taken?(&1, own_id))
        )
    end
  end

  defp slug_taken?(slug, own_id) do
    query = from(p in Product, where: p.slug == ^slug)
    query = if own_id, do: where(query, [p], p.id != ^own_id), else: query
    Repo.exists?(query)
  end

  def list_category_products(branch_id, category_id) do
    Product
    |> join(:inner, [p], owners in subquery(Relations.owners_query("Product")),
      on: owners.id == p.id
    )
    |> select_merge([p, owners], %{owner_snapshot: owners.owner_ids})
    |> where(
      [p, owners],
      type(^branch_id, :binary_id) in owners.owner_ids and p.category_id == ^category_id
    )
    |> where([p], is_nil(p.deleted_at))
    |> order_by([p], asc_nulls_last: p.order, asc: p.name, asc: p.id)
    |> preload(:media)
    |> Repo.all()
  end

  def update_product_order(staff, %Product{} = product, branch_id, {above, below}) do
    Repo.transaction(fn ->
      {current, owners} = SharedOwnership.current!(product, [above, below])
      SharedOwnership.lock!(Category, [current.category_id])
      SharedOwnership.lock_branches!(owners)

      with true <- branch_id in owners,
           :ok <-
             SharedOwnership.authorize(Identity.fresh_staff(staff), "products.update", owners),
           true <- branch_id in SharedOwnership.branches("Category", current.category_id),
           rows <- list_category_products(branch_id, current.category_id),
           {:ok, a, b} <- Neighbors.orders(rows, current.id, above, below),
           {:ok, updated} <-
             current |> Ecto.Changeset.change(order: calculate_new_order(a, b)) |> Repo.update() do
        Catalogs.bump_versions(owners)
        {updated, owners}
      else
        false -> Repo.rollback(:forbidden)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {updated, owners}} ->
        publish_updated(owners, updated)
        {:ok, updated}

      error ->
        error
    end
  end

  def update_product_order(_, _, _, _), do: {:error, :forbidden}

  defp put_order(changeset) do
    new? = is_nil(changeset.data.id)

    if new? or Ecto.Changeset.changed?(changeset, :category_id) do
      category_id = Ecto.Changeset.get_field(changeset, :category_id)
      Ecto.Changeset.put_change(changeset, :order, next_order(category_id))
    else
      changeset
    end
  end

  defp next_order(nil), do: nil

  defp next_order(category_id) do
    max_order =
      Product
      |> where([p], p.category_id == ^category_id and is_nil(p.deleted_at))
      |> select([p], max(p.order))
      |> Repo.one()

    (max_order || 0.0) + 1.0
  end

  defp calculate_new_order(above_order, below_order)
       when not is_nil(above_order) and not is_nil(below_order) do
    (above_order + below_order) / 2.0
  end

  defp calculate_new_order(nil, below_order) when not is_nil(below_order) do
    if below_order > 0.0 do
      below_order / 2.0
    else
      below_order - 1.0
    end
  end

  defp calculate_new_order(above_order, nil) when not is_nil(above_order) do
    above_order + 1.0
  end

  defp calculate_new_order(nil, nil), do: 1.0

  def soft_delete_product(staff, %Product{} = product) do
    Catalogs.audit_transaction(
      fn -> do_soft_delete_product(staff, product) end,
      staff,
      "product.deleted"
    )
  end

  defp do_soft_delete_product(staff, product) do
    Repo.transaction(fn ->
      {current, owners} = SharedOwnership.current!(product)
      SharedOwnership.lock_branches!(owners)

      with :ok <-
             SharedOwnership.authorize(Identity.fresh_staff(staff), "products.delete", owners),
           {:ok, deleted} <-
             current
             |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
             |> Repo.update() do
        Catalogs.bump_versions(owners)
        {deleted, owners}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {deleted, owners}} ->
        publish_deleted(deleted, owners)
        {:ok, deleted}

      error ->
        error
    end
  end

  defp publish_deleted(product, owners) do
    invalidate_menu_caches(owners)

    Enum.each(owners, fn branch_id ->
      Repo.after_commit(
        {:product_deleted, branch_id, product.id},
        product,
        fn _, latest -> latest end,
        fn product ->
          broadcast_change(branch_id, {:product_deleted, product})
        end
      )
    end)
  end

  def soft_delete_products(staff, branch_id, ids) when is_list(ids) do
    Repo.transaction(fn ->
      products = SharedOwnership.lock!(Product, ids)
      affected = SharedOwnership.branches_by_id("Product", Enum.map(products, & &1.id))
      owners = affected |> Map.values() |> List.flatten() |> Enum.uniq()
      SharedOwnership.lock_branches!([branch_id | owners])
      staff = Identity.fresh_staff(staff)

      unless Enum.all?(affected, fn {_, ids} -> branch_id in ids end) and
               SharedOwnership.authorize(staff, "products.delete", [branch_id | owners]) == :ok,
             do: Repo.rollback(:forbidden)

      now = DateTime.utc_now(:second)

      {_, deleted} =
        Product
        |> where([p], p.id in ^ids and is_nil(p.deleted_at))
        |> select([p], p)
        |> Repo.update_all(set: [deleted_at: now, updated_at: now])

      Catalogs.bump_versions(owners)

      Enum.each(deleted, fn product ->
        publish_deleted(product, Map.fetch!(affected, product.id))
        record_import!(staff, "product.deleted", product, branch_id)
      end)

      {deleted, affected}
    end)
    |> case do
      {:ok, {deleted, _affected}} ->
        {:ok, deleted}

      error ->
        error
    end
  end

  def subscribe_branch(branch_id) when not is_nil(branch_id) do
    Phoenix.PubSub.subscribe(Delivest.PubSub, "branch_products:#{branch_id}")
  end

  def subscribe_branch(_), do: :ok

  defp broadcast_change(branch_id, message) when not is_nil(branch_id) do
    Phoenix.PubSub.broadcast(Delivest.PubSub, "branch_products:#{branch_id}", message)
  end

  defp broadcast_change(_, _), do: :ok

  defp maybe_put_crm_ids(changeset, branch_id), do: ProductCrmIds.put(changeset, branch_id)

  defp invalidate_menu_cache(branch_id) when not is_nil(branch_id),
    do: invalidate_menu_caches([branch_id])

  defp invalidate_menu_cache(_) do
    Cachex.clear(:stock_cache)
    Cachex.clear(:promo_cache)
  end

  defp invalidate_menu_caches(branch_ids) do
    Delivest.Net.Catalogs.invalidate_menu_caches(branch_ids)

    Repo.after_commit(:product_related_caches, MapSet.new(branch_ids), &MapSet.union/2, fn ids ->
      Enum.each(ids, fn branch_id ->
        Cachex.del(:stock_cache, branch_id)
        Cachex.del(:promo_cache, branch_id)
      end)
    end)
  end

  defp only_ids(query, nil), do: query
  defp only_ids(query, ids), do: where(query, [p], p.id in ^ids)

  defp maybe_preload_query(query, opts) do
    case Keyword.get(opts, :preload) do
      nil -> query
      preloads -> preload(query, ^preloads)
    end
  end

  defp maybe_preload_branch_query(query, opts, branch_id) do
    case Keyword.get(opts, :preload) do
      nil -> query
      preloads -> preload(query, ^BranchScope.preloads(Product, branch_id, preloads))
    end
  end
end
