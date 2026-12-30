defmodule Delivest.Net.Products do
  import Ecto.Query

  alias Delivest.Net.{Catalogs, Category, Product, ProductCrmIds, SharedOwnership}
  alias Ecto.Multi
  alias Delivest.{Repo, Identity, Relations}
  alias Delivest.Audit
  alias Delivest.Relations.EntityRelation

  def list_staff_products_for_branch(staff, branch_id, params \\ %{}, opts \\ []) do
    staff = Identity.fresh_staff(staff)

    if Identity.authorize(staff, "products.read", branch_id) == :ok do
      product_ids = Relations.list_target_ids("Branch", branch_id, "Product")

      Product
      |> where([p], p.id in ^product_ids)
      |> where([p], is_nil(p.deleted_at))
      |> only_ids(Keyword.get(opts, :only_ids))
      |> maybe_preload_query(opts)
      |> run_staff_product_page(params)
    else
      {:error, :forbidden}
    end
  end

  defp run_staff_product_page(query, params) do
    case Flop.validate(params, for: Product) do
      {:ok, flop} ->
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
    Product
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
    )
    |> where([p], is_nil(p.deleted_at) and p.is_active == true)
    |> order_by([p], p.id)
    |> lock("FOR UPDATE OF p0")
    |> Repo.all()
  end

  def list_branch_products(branch_id, opts \\ []) do
    product_ids = Relations.list_target_ids("Branch", branch_id, "Product")

    Product
    |> where([p], p.id in ^product_ids and is_nil(p.deleted_at) and p.is_active == true)
    |> order_by([p], asc: p.name)
    |> maybe_preload_query(opts)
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
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
    )
    |> where([p], p.id in ^ids and is_nil(p.deleted_at) and p.is_active == true)
    |> maybe_preload_query(opts)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def list_branch_menu_products_by_ids(_branch_id, []), do: %{}

  def list_branch_menu_products_by_ids(branch_id, ids) when is_list(ids) do
    Product
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
    )
    |> join(:inner, [p], c in Category, on: c.id == p.category_id)
    |> join(:inner, [_p, _r, c], cr in EntityRelation,
      on:
        cr.to_id == c.id and cr.to_entity_type == "Category" and
          cr.from_entity_type == "Branch" and cr.from_id == ^branch_id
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
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
    )
    |> where([p], p.id in ^ids)
    |> maybe_preload_query(opts)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def list_branch_products_by_refs(branch_id, ids, slugs) do
    Product
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
    )
    |> where(
      [p],
      (p.id in ^ids or p.slug in ^slugs) and is_nil(p.deleted_at) and p.is_active == true
    )
    |> preload([:category, :media])
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def product_available_in_branch?(product_id, nil),
    do: product_id |> available_query() |> Repo.exists?()

  def product_available_in_branch?(product_id, branch_id) do
    product_id
    |> available_query()
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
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
    result = persist_create(staff, branch_id, attrs)
    with {:ok, product} <- result, do: publish_created(branch_id, product)
    Audit.track(result, staff, "product.created", branch_id: branch_id)
  end

  @doc false
  def persist_create(staff, branch_id, attrs) do
    staff = Identity.fresh_staff(staff)

    if Identity.authorize(staff, "products.create", branch_id) == :ok do
      Multi.new()
      |> Multi.run(:tag_membership, fn _repo, _changes ->
        {:ok, lock_tag_changes(attrs)}
      end)
      |> Multi.insert(
        :product,
        %Product{}
        |> Product.changeset(attrs)
        |> ProductCrmIds.put(branch_id)
        |> put_slug()
        |> put_order()
      )
      |> Multi.run(:relation_branch, fn repo, %{product: product} ->
        case Relations.create_relation(
               repo,
               "Branch",
               branch_id,
               "Product",
               product.id,
               %{}
             ) do
          {:ok, relation} -> {:ok, relation}
          {:error, reason} -> {:error, reason}
        end
      end)
      |> Multi.run(:catalog_version, fn _repo, _changes ->
        {:ok, Delivest.Net.Catalogs.bump_versions([branch_id])}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{product: created_product}} ->
          {:ok, created_product}

        {:error, _failed_operation, error, _changes_so_far} ->
          {:error, ProductCrmIds.lift_errors(error)}
      end
    else
      {:error, :forbidden}
    end
  end

  def import_products(staff, branch_id, rows) do
    staff = Identity.fresh_staff(staff)

    if Delivest.Features.enabled?("product_import", {:branch, branch_id}) and
         Identity.authorize(staff, "products.create", branch_id) == :ok do
      Repo.transaction(fn ->
        Catalogs.lock_tag_membership(:assign)

        {products, _categories} =
          Enum.map_reduce(rows, %{}, &import_row(staff, branch_id, &1, &2))

        Delivest.Net.Catalogs.bump_versions([branch_id])
        products
      end)
      |> case do
        {:ok, products} ->
          invalidate_menu_cache(branch_id)

          Enum.each(products, fn product ->
            broadcast_change(branch_id, {:product_created, product})
            Audit.record(staff, "product.created", product, branch_id: branch_id)
          end)

          {:ok, products}

        error ->
          error
      end
    else
      {:error, :forbidden}
    end
  end

  defp import_row(staff, branch_id, row, categories) do
    {category_id, categories} = import_category(staff, branch_id, row["category"], categories)
    attrs = row |> Map.delete("category") |> Map.put("category_id", category_id)

    with {:ok, product} <-
           %Product{}
           |> Product.changeset(attrs)
           |> ProductCrmIds.put(branch_id)
           |> put_slug()
           |> put_order()
           |> Repo.insert(),
         {:ok, _relation} <-
           Relations.create_relation(Repo, "Branch", branch_id, "Product", product.id, %{}) do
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
      {:ok, id} ->
        {id, categories}

      :error ->
        case Delivest.Net.Categories.find_or_create_category_by_name(staff, branch_id, name) do
          {:ok, category} -> {category.id, Map.put(categories, key, category.id)}
          {:error, reason} -> Repo.rollback(reason)
        end
    end
  end

  def update_product(staff, %Product{} = updateble_product, attrs) do
    result =
      case persist_update(staff, updateble_product, attrs) do
        {:ok, {product, branch_ids}} ->
          publish_updated(branch_ids, product)
          {:ok, product}

        error ->
          error
      end

    Audit.track(result, staff, "product.updated")
  end

  @doc "Atomically accepts a fresh CRM price for a product owned only by the selected branch."
  def accept_crm_price(staff, branch_id, product_id, external_id, price) do
    staff = Identity.fresh_staff(staff)

    Repo.transaction(fn ->
      product =
        Product
        |> where([p], p.id == ^product_id and is_nil(p.deleted_at))
        |> lock("FOR UPDATE")
        |> Repo.one()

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
        Audit.publish(event)
        notify_product_changed(branch_id, updated)
        {:ok, updated}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def notify_product_changed(branch_id, product) do
    invalidate_menu_cache(branch_id)
    broadcast_change(branch_id, {:product_updated, product})
  end

  @doc false
  def publish_created(branch_id, product) do
    invalidate_menu_cache(branch_id)
    broadcast_change(branch_id, {:product_created, product})
  end

  @doc false
  def publish_updated(branch_ids, product), do: publish_updates([{product, branch_ids}])

  @doc false
  def publish_updates(updates) do
    updates |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq() |> invalidate_menu_caches()

    for {product, branch_ids} <- updates, branch_id <- branch_ids do
      broadcast_change(branch_id, {:product_updated, product})
    end

    :ok
  end

  @doc false
  def persist_update(staff, %Product{} = updateble_product, attrs, opts \\ []) do
    staff = Identity.fresh_staff(staff)
    branch_ids = SharedOwnership.branches("Product", updateble_product.id)
    crm_branch_id = Map.get(attrs, "branch_id") || Map.get(attrs, :branch_id)
    crm_ids? = Map.has_key?(attrs, "crm_ids") || Map.has_key?(attrs, :crm_ids)
    loaded = Repo.preload(updateble_product, :external_ids, force: true)
    changeset = Product.changeset(loaded, attrs)

    shared_change? =
      Keyword.get(opts, :shared_change, false) or
        Enum.any?(Map.keys(changeset.changes), &(&1 != :crm_ids))

    crm_branch_id = crm_branch_id || if(length(branch_ids) == 1, do: hd(branch_ids))

    crm_allowed? =
      not crm_ids? or
        (crm_branch_id in branch_ids and
           Identity.authorize(staff, "products.update", crm_branch_id) == :ok)

    shared_allowed? =
      if shared_change? or not crm_ids?,
        do:
          SharedOwnership.authorize(staff, "products.update", "Product", updateble_product.id) ==
            :ok,
        else: true

    if crm_allowed? and shared_allowed? do
      affected_branch_ids =
        if shared_change? or not crm_ids?, do: branch_ids, else: [crm_branch_id]

      changeset
      |> maybe_put_crm_ids(crm_branch_id)
      |> then(&if(shared_change?, do: &1 |> put_slug() |> put_order(), else: &1))
      |> then(fn changeset ->
        SharedOwnership.write(affected_branch_ids, fn ->
          lock_tag_changes(changeset.changes)
          Repo.update(changeset)
        end)
      end)
      |> case do
        {:ok, updated_product} ->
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
    product_ids = Relations.list_target_ids("Branch", branch_id, "Product")

    Product
    |> where([p], p.slug == ^slug and p.id in ^product_ids)
    |> where([p], is_nil(p.deleted_at) and p.is_active == true)
    |> Repo.one()
  end

  def list_branch_products_by_slugs(_branch_id, []), do: %{}

  def list_branch_products_by_slugs(branch_id, slugs) when is_list(slugs) do
    Product
    |> join(:inner, [p], r in EntityRelation,
      on:
        r.to_id == p.id and r.to_entity_type == "Product" and
          r.from_entity_type == "Branch" and r.from_id == ^branch_id
    )
    |> where([p], p.slug in ^slugs and is_nil(p.deleted_at) and p.is_active == true)
    |> preload(:media)
    |> Repo.all()
    |> Map.new(&{&1.slug, &1})
  end

  def list_product_options_for_branch(branch_id) do
    product_ids = Relations.list_target_ids("Branch", branch_id, "Product")

    Product
    |> where([p], p.id in ^product_ids and is_nil(p.deleted_at))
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
    product_ids = Relations.list_target_ids("Branch", branch_id, "Product")

    Product
    |> where([p], p.id in ^product_ids and p.category_id == ^category_id)
    |> where([p], is_nil(p.deleted_at))
    |> order_by([p], asc_nulls_last: p.order, asc: p.name)
    |> preload(:media)
    |> Repo.all()
  end

  def update_product_order(staff, %Product{} = product, above_order, below_order) do
    staff = Identity.fresh_staff(staff)

    if SharedOwnership.authorize(staff, "products.update", "Product", product.id) == :ok do
      branch_ids = SharedOwnership.branches("Product", product.id)

      product
      |> Ecto.Changeset.change(order: calculate_new_order(above_order, below_order))
      |> then(&SharedOwnership.write(branch_ids, fn -> Repo.update(&1) end))
      |> case do
        {:ok, updated_product} ->
          publish_updated(branch_ids, updated_product)
          {:ok, updated_product}

        {:error, changeset} ->
          {:error, changeset}
      end
    else
      {:error, :forbidden}
    end
  end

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
    staff
    |> do_soft_delete_product(product)
    |> Audit.track(staff, "product.deleted")
  end

  defp do_soft_delete_product(staff, %Product{} = product) do
    staff = Identity.fresh_staff(staff)

    if SharedOwnership.authorize(staff, "products.delete", "Product", product.id) == :ok do
      branch_ids = SharedOwnership.branches("Product", product.id)

      with {:ok, deleted_product} <-
             product
             |> Ecto.Changeset.change(%{deleted_at: DateTime.utc_now(:second)})
             |> then(&SharedOwnership.write(branch_ids, fn -> Repo.update(&1) end)) do
        Enum.each(branch_ids, fn branch_id ->
          invalidate_menu_cache(branch_id)
          broadcast_change(branch_id, {:product_deleted, deleted_product})
        end)

        {:ok, deleted_product}
      end
    else
      {:error, :forbidden}
    end
  end

  def soft_delete_products(staff, branch_id, ids) when is_list(ids) do
    staff = Identity.fresh_staff(staff)
    branch_product_ids = Relations.list_target_ids("Branch", branch_id, "Product")
    selected_ids = Enum.uniq(ids)

    if Enum.all?(selected_ids, &(&1 in branch_product_ids)) and
         Identity.authorize(staff, "products.delete", branch_id) == :ok and
         Enum.all?(
           selected_ids,
           &(SharedOwnership.authorize(staff, "products.delete", "Product", &1) == :ok)
         ) do
      affected = Map.new(selected_ids, &{&1, SharedOwnership.branches("Product", &1)})
      now = DateTime.utc_now(:second)

      owner_ids = affected |> Map.values() |> List.flatten() |> Enum.uniq()

      {:ok, {_count, deleted}} =
        SharedOwnership.write(owner_ids, fn ->
          Product
          |> where([p], p.id in ^ids and p.id in ^branch_product_ids and is_nil(p.deleted_at))
          |> select([p], p)
          |> Repo.update_all(set: [deleted_at: now, updated_at: now])
          |> then(&{:ok, &1})
        end)

      Enum.each(deleted, fn product ->
        Enum.each(Map.get(affected, product.id, []), fn owner_id ->
          invalidate_menu_cache(owner_id)
          broadcast_change(owner_id, {:product_deleted, product})
        end)

        Audit.record(staff, "product.deleted", product, branch_id: branch_id)
      end)

      {:ok, deleted}
    else
      {:error, :forbidden}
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

    Enum.each(branch_ids, fn branch_id ->
      Cachex.del(:stock_cache, branch_id)
      Cachex.del(:promo_cache, branch_id)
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
end
