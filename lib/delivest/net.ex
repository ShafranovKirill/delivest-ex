defmodule Delivest.Net do
  @moduledoc "Catalog facade for product, category, stock and ownership commands."
  import Ecto.Query

  @doc "Read active products in a demo branch through catalog ownership."
  def demo_active_products(repo, branch_id, ids) when is_list(ids) do
    {edges, branch_id, ids} = Delivest.Relations.demo_product_edges(repo, branch_id, ids)

    repo.all(
      from(p in Delivest.Net.Product,
        join: r in subquery(edges),
        on: r.from_id == ^branch_id and r.to_id == p.id,
        where: p.id in ^ids and p.is_active and is_nil(p.deleted_at)
      )
    )
  end

  @doc "Read-only catalog references for snapshot storage auditing."
  def snapshot_audit_records do
    %{
      product: Delivest.Repo.all(Delivest.Net.Product),
      stock: Delivest.Repo.all(Delivest.Net.Stock),
      modifier: Delivest.Repo.all(Delivest.Net.Modifier),
      tag: Delivest.Repo.all(Delivest.Net.ProductTag)
    }
  end

  alias Delivest.Net.{
    Catalogs,
    Categories,
    ProductCopier,
    Products,
    ProductTags,
    PublicOffers,
    StaffCatalog,
    Stocks
  }

  @doc "Load the cart's product metadata in one branch-scoped catalog query."
  def cart_catalog(branch_id, product_ids, opts \\ []),
    do: Products.list_branch_cart_products_by_ids(branch_id, product_ids, opts)

  @doc "Load modifier groups for all cart products together."
  def cart_modifier_groups(product_ids), do: Delivest.Net.Modifiers.for_products(product_ids)

  def cart_resolve_modifiers(groups, selection),
    do: Delivest.Net.Modifiers.resolve(groups, selection)

  def cart_modifier_price(choices), do: Delivest.Net.Modifiers.price(choices)

  def cart_explicitly_selected?(selection, choices),
    do: Delivest.Net.ComboAvailability.explicitly_selected?(selection, choices)

  def cart_selected_available?(groups, choices, unavailable_components),
    do:
      Delivest.Net.ComboAvailability.selected_available?(
        groups,
        choices,
        unavailable_components
      )

  def cart_unavailable_component_ids(branch_id, groups),
    do: Delivest.Net.ComboAvailability.unavailable_component_ids(branch_id, groups)

  @doc "Branch-scoped catalog facts needed for one repeat-order batch."
  def cart_repeat_catalog(branch_id, lines) do
    ids = lines |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    available = available_product_combo_flags(ids, branch_id)

    stopped =
      if branch_id && ids != [],
        do: Delivest.Net.Stops.stopped_ids(branch_id),
        else: MapSet.new()

    allowed =
      Enum.filter(lines, fn {id, _, _} ->
        Map.has_key?(available, id) and not MapSet.member?(stopped, id)
      end)

    choice_ids = for {id, _, selection} <- allowed, selection != :as_sold, uniq: true, do: id

    groups =
      if choice_ids == [],
        do: %{},
        else: Delivest.Net.Modifiers.for_products(choice_ids)

    modifier_stops =
      if branch_id && choice_ids != [],
        do: Delivest.Net.Modifiers.stopped_ids(branch_id),
        else: MapSet.new()

    unavailable =
      if branch_id do
        combos = Map.filter(groups, fn {id, _} -> available[id] end)
        Delivest.Net.ComboAvailability.unavailable_component_ids(branch_id, combos, stopped)
      else
        MapSet.new()
      end

    %{
      available: available,
      allowed: allowed,
      stopped: stopped,
      groups: groups,
      modifier_stops: modifier_stops,
      unavailable: unavailable
    }
  end

  defdelegate staff_catalog_authorized?(staff, branch_id, permission),
    to: StaffCatalog,
    as: :authorized?

  defdelegate staff_category_options(staff, branch_id), to: StaffCatalog, as: :category_options

  defdelegate staff_category_products(staff, branch_id, category_id),
    to: StaffCatalog,
    as: :category_products

  defdelegate staff_product(staff, branch_id, id, opts \\ []), to: StaffCatalog, as: :product
  defdelegate staff_category(staff, branch_id, id), to: StaffCatalog, as: :category

  defdelegate menu_import_diff(branch_id, provider, menu),
    to: Delivest.Net.MenuImport,
    as: :diff

  defdelegate menu_import_apply(staff, branch_id, provider, menu),
    to: Delivest.Net.MenuImport,
    as: :apply

  defdelegate save_product_editor(staff, branch_id, snapshot, attrs),
    to: Delivest.Net.ProductEditor,
    as: :save

  defdelegate apply_product_operations(staff, preview, choices),
    to: Delivest.Net.ProductOperations,
    as: :apply_changes

  defdelegate accept_crm_price(staff, branch_id, product_id, external_id, price),
    to: Delivest.Net.Products

  defdelegate put_modifier_crm_id(staff, modifier, branch_id, provider, value),
    to: Delivest.Net.Modifiers,
    as: :put_crm_id

  defdelegate set_product_stars(staff, branch_id, product_id, attrs),
    to: Delivest.Net.ProductRewards,
    as: :set_product

  defdelegate set_products_stars(staff, branch_id, products),
    to: Delivest.Net.ProductRewards,
    as: :set_products

  defdelegate replace_external_stops(branch_id, provider, product_ids),
    to: Delivest.Net.Stops,
    as: :replace_external

  def product_external_id?(branch_id, product_id, provider),
    do: Delivest.Net.ProductCrmIds.product_external_id?(branch_id, product_id, provider)

  defdelegate snapshot_lock_catalog!(product_ids, group_ids, category_ids),
    to: Delivest.Net.SnapshotCatalog,
    as: :lock_catalog!

  defdelegate snapshot_put_category(staff, item, fields, branch_ids),
    to: Delivest.Net.SnapshotCatalog,
    as: :put_category

  defdelegate snapshot_put_product(staff, item, fields, branch_ids),
    to: Delivest.Net.SnapshotCatalog,
    as: :put_product

  defdelegate snapshot_put_group(item, fields), to: Delivest.Net.SnapshotCatalog, as: :put_group
  defdelegate snapshot_put_tag(item, fields), to: Delivest.Net.SnapshotCatalog, as: :put_tag

  defdelegate snapshot_put_modifier(item, fields),
    to: Delivest.Net.SnapshotCatalog,
    as: :put_modifier

  defdelegate snapshot_put_link(item), to: Delivest.Net.SnapshotCatalog, as: :put_link

  defdelegate snapshot_put_frontpad_id(branch_id, binding),
    to: Delivest.Net.SnapshotCatalog,
    as: :put_frontpad_id

  defdelegate snapshot_attach(branch_id, type, id),
    to: Delivest.Net.SnapshotCatalog,
    as: :attach

  defdelegate list_category_for_branch(branch_id, opts \\ []), to: Categories
  defdelegate list_staff_categories_for_branch(staff, branch_id, opts \\ []), to: Categories
  defdelegate list_branch_categories(branch_id), to: Categories
  defdelegate get_category(id, opts \\ []), to: Categories
  defdelegate create_category(staff, branch_id, attrs), to: Categories

  defdelegate update_category(staff, updateble_category, attrs), to: Categories
  defdelegate delete_category(staff, category), to: Categories
  defdelegate update_category_order(staff, category, branch_id, neighbors), to: Categories

  defdelegate list_staff_products_for_branch(staff, branch_id, params \\ %{}, opts \\ []),
    to: Products

  defdelegate create_product(staff, branch_id, attrs), to: Products
  defdelegate import_products(staff, branch_id, rows), to: Products
  defdelegate available_product_combo_flags(ids, branch_id), to: Products
  defdelegate product_available_in_branch?(product_id, branch_id), to: Products
  defdelegate update_product(staff, product, attrs), to: Products
  defdelegate soft_delete_product(staff, product), to: Products
  defdelegate soft_delete_products(staff, branch_id, ids), to: Products
  defdelegate get_product(id, opts), to: Products
  defdelegate list_products_by_ids(ids, opts \\ []), to: Products
  defdelegate list_branch_products_by_ids(branch_id, ids, opts \\ []), to: Products
  defdelegate list_branch_products(branch_id, opts \\ []), to: Products
  defdelegate list_category_products(branch_id, category_id), to: Products

  defdelegate update_product_order(staff, product, branch_id, neighbors),
    to: Products

  defdelegate copy_products(staff, selection, from_branch_id, to_branch_id),
    to: ProductCopier,
    as: :copy

  defdelegate get_branch_product_by_slug(branch_id, slug), to: Products
  defdelegate list_product_options_for_branch(branch_id), to: Products
  defdelegate list_branch_products_by_slugs(branch_id, slugs), to: Products

  defdelegate list_staff_stocks_for_branch(staff, branch_id), to: Stocks
  defdelegate list_stocks_for_branch(branch_id), to: Stocks
  defdelegate create_stock(staff, branch_id, attrs), to: Stocks

  defdelegate stock_product_options(branch_id), to: Stocks
  defdelegate stock_products_query(branch_id), to: Delivest.Net.StockProducts, as: :query
  defdelegate update_stock(staff, stock, attrs), to: Stocks
  defdelegate update_stock_order(staff, stock, branch_id, neighbors), to: Stocks
  defdelegate delete_stock(staff, stock), to: Stocks

  defdelegate list_product_tags, to: ProductTags, as: :list_tags
  defdelegate get_product_tag(id), to: ProductTags, as: :get_tag
  defdelegate change_product_tag(tag, attrs \\ %{}), to: ProductTags, as: :change_tag
  defdelegate create_product_tag(staff, attrs, upload \\ nil), to: ProductTags, as: :create_tag

  defdelegate update_product_tag(staff, tag, attrs, upload \\ nil),
    to: ProductTags,
    as: :update_tag

  defdelegate delete_product_tag(staff, tag), to: ProductTags, as: :delete_tag
  defdelegate product_tag_icon_url(tag), to: ProductTags, as: :icon_url

  defdelegate active_offer_branch(branch_id), to: PublicOffers, as: :active_branch

  defdelegate active_public_offer_branch_fresh(branch_id),
    to: PublicOffers,
    as: :active_branch_fresh

  defdelegate public_offer_stop_snapshot(branch_id), to: PublicOffers, as: :stop_snapshot
  defdelegate base_public_offer_product(branch_id, key), to: PublicOffers, as: :base_product

  defdelegate base_public_offer_category_preview(branch_id, category_id),
    to: PublicOffers,
    as: :base_category_preview

  defdelegate base_public_offer_batches(branch_id), to: PublicOffers, as: :base_batches
  defdelegate decorate_public_offers(categories, branch_id), to: PublicOffers, as: :decorate

  defdelegate decorate_public_offers(categories, branch_id, fresh?, snapshot),
    to: PublicOffers,
    as: :decorate

  defdelegate base_menu(branch_id), to: Catalogs
  defdelegate catalog_version(branch_id), to: Catalogs
  defdelegate catalog_changed(branch_id), to: Catalogs

  def get_branch_product(branch_id, id, opts \\ []),
    do: Delivest.Net.BranchScope.fetch(Delivest.Net.Product, branch_id, id, opts)

  def get_branch_category(branch_id, id, opts \\ []),
    do: Delivest.Net.BranchScope.fetch(Delivest.Net.Category, branch_id, id, opts)

  def get_branch_stock(branch_id, id, opts \\ []),
    do: Delivest.Net.BranchScope.fetch(Delivest.Net.Stock, branch_id, id, opts)

  defdelegate clear_menu_cache(branch_id), to: Catalogs
end
