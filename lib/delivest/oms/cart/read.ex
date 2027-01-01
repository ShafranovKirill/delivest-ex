defmodule Delivest.Oms.Cart.Read do
  @moduledoc "Unpriced cart projection from catalog batches, including unavailable rows."
  alias Delivest.Repo
  alias Delivest.Net
  import Ecto.Query, warn: false
  alias Delivest.Oms.{CartOwnership, CartPricing, CartRevision}
  alias Delivest.Oms.{Cart, CartItem, CartLines, CartView}

  @cache_store :cart_cache
  @cache_ttl :timer.hours(2)

  def build_cart_view(cart_id) when is_integer(cart_id) or is_binary(cart_id) do
    case Repo.get(Cart, cart_id) do
      nil -> nil
      cart -> build_cart_view(cart)
    end
  end

  def build_cart_view(%Cart{} = cart) do
    cart = Repo.preload(cart, :items)
    do_build_cart_view(cart, cart.items)
  end

  def build_cart_view(%Cart{} = cart, products) when is_map(products) do
    cart = Repo.preload(cart, :items)
    do_build_cart_view(cart, cart.items, products)
  end

  defp do_build_cart_view(%Cart{} = cart, items) when is_list(items) do
    product_ids = Enum.map(items, & &1.product_id) |> Enum.uniq()

    products_map =
      Net.cart_catalog(cart.branch_id, product_ids, preload: [:media])

    do_build_cart_view(cart, items, products_map)
  end

  defp do_build_cart_view(%Cart{} = cart, items, products_map) when is_list(items) do
    product_ids = Enum.map(items, & &1.product_id) |> Enum.uniq()
    groups = Net.cart_modifier_groups(product_ids)
    unavailable_components = Net.cart_unavailable_component_ids(cart.branch_id, groups)

    {view_items, total_qty, total_amt} =
      Enum.reduce(items, {[], 0, 0}, fn item, {acc_items, acc_qty, acc_amt} ->
        case Map.get(products_map, item.product_id) do
          nil ->
            {[unavailable_item(item, nil, :product_missing) | acc_items], acc_qty, acc_amt}

          product ->
            product_groups = Map.get(groups, item.product_id, [])
            choices = current_choices(item, product_groups)

            if item.modifier_key == CartLines.star_key() do
              if product.is_active && is_nil(product.deleted_at) &&
                   is_integer(product.stars_price) do
                view_item = %{
                  key: CartLines.item_key(item.product_id, item.modifier_key),
                  product_id: item.product_id,
                  category_id: product.category_id,
                  name: product.name,
                  image_url: Delivest.Media.thumb_url_from_file(product.media),
                  price: product.price,
                  quantity: item.quantity,
                  total_price: 0,
                  base_total: product.price * item.quantity,
                  stars: true,
                  stars_price: product.stars_price,
                  modifiers: []
                }

                {[view_item | acc_items], acc_qty + item.quantity, acc_amt}
              else
                {[unavailable_item(item, product, :product_unavailable) | acc_items], acc_qty,
                 acc_amt}
              end
            else
              combo_valid =
                not product.is_combo or
                  (choices != :gone and
                     Net.cart_explicitly_selected?(item.modifiers, choices) and
                     Net.cart_selected_available?(
                       product_groups,
                       choices,
                       unavailable_components
                     ))

              if product.is_active && is_nil(product.deleted_at) && choices != :gone &&
                   combo_valid do
                price = product.price + Net.cart_modifier_price(choices)
                item_total = price * item.quantity

                view_item = %{
                  key: CartLines.item_key(item.product_id, item.modifier_key),
                  product_id: item.product_id,
                  category_id: product.category_id,
                  name: product.name,
                  image_url: Delivest.Media.thumb_url_from_file(product.media),
                  price: price,
                  quantity: item.quantity,
                  total_price: item_total,
                  modifiers: choices
                }

                {[view_item | acc_items], acc_qty + item.quantity, acc_amt + item_total}
              else
                reason =
                  if choices == :gone, do: :modifier_unavailable, else: :product_unavailable

                {[unavailable_item(item, product, reason) | acc_items], acc_qty, acc_amt}
              end
            end
        end
      end)

    %CartView{
      id: cart.id,
      session_id: cart.session_id,
      staff_id: cart.staff_id,
      branch_id: cart.branch_id,
      client_id: cart.client_id,
      fulfillment_type: cart.fulfillment_type,
      promo_code: cart.promo_code,
      promo_gifts: cart.promo_gifts || %{},
      items: Enum.reverse(view_items),
      total_quantity: total_qty,
      subtotal_amount: total_amt,
      total_amount: total_amt
    }
  end

  defp unavailable_item(item, product, reason) do
    %{
      key: CartLines.item_key(item.product_id, item.modifier_key),
      product_id: item.product_id,
      category_id: if(product, do: product.category_id, else: nil),
      name: if(product, do: product.name, else: "Unavailable product"),
      image_url: if(product, do: Delivest.Media.thumb_url_from_file(product.media), else: nil),
      price: if(product, do: product.price, else: 0),
      quantity: item.quantity,
      total_price: 0,
      base_total: 0,
      modifiers: [],
      unavailable: true,
      unavailable_reason: reason
    }
  end

  defp current_choices(%CartItem{modifiers: []}, _groups), do: []

  defp current_choices(%CartItem{modifiers: modifiers}, groups) do
    case Net.cart_resolve_modifiers(groups, modifiers) do
      {:ok, choices} -> choices
      {:error, _reason} -> :gone
    end
  end

  def get_cart(opts) when is_list(opts), do: price_if_present(lookup_snapshot(opts))

  defp price_if_present(nil), do: nil
  defp price_if_present(snapshot), do: CartPricing.apply(snapshot)

  def lookup_snapshot(opts) do
    case CartOwnership.lookup(opts) do
      {%Cart{} = cart, version, epoch} ->
        fetch_snapshot(
          cart.id,
          Keyword.get(opts, :force, false),
          {cart, version, epoch}
        )

      nil ->
        nil
    end
  end

  def get_cart_by_id(cart_id, opts \\ []) when is_integer(cart_id) or is_binary(cart_id) do
    fetch_snapshot(cart_id, Keyword.get(opts, :force, false)) |> price_if_present()
  end

  def get_cart_by_id_for_session(cart_id, session_id, opts \\ []) do
    snapshot_for_session(cart_id, session_id, opts) |> price_if_present()
  end

  @doc false
  def snapshot_by_id(cart_id), do: fetch_snapshot(cart_id, false)

  @doc false
  def snapshot_for_session(cart_id, session_id, opts \\ [])
  def snapshot_for_session(_cart_id, nil, _opts), do: nil

  def snapshot_for_session(cart_id, session_id, opts) do
    case Ecto.UUID.cast(cart_id) do
      {:ok, uuid} ->
        fetch_snapshot(
          uuid,
          Keyword.get(opts, :force, false),
          CartOwnership.by_scope(uuid, {:session, session_id})
        )

      :error ->
        nil
    end
  end

  def fetch_snapshot(cart_id, force?, loaded \\ :fetch) do
    loaded = if loaded == :fetch, do: CartOwnership.by_scope(cart_id), else: loaded

    case loaded do
      nil ->
        nil

      {cart, version, epoch} ->
        items =
          Repo.all(
            from(ci in CartItem,
              where: ci.cart_id == ^cart_id,
              order_by: [asc: ci.inserted_at, asc: ci.id]
            )
          )

        revision = CartRevision.from_raw(cart, version, items, epoch)
        cart = %{cart | items: items}

        case {force?, cache_get(cart_id)} do
          {false,
           {:ok,
            %CartView{
              catalog_version: ^version,
              revision: ^revision,
              points_earned: _,
              base_stars: _,
              product_stars: _,
              pricing_source_key: nil,
              promo_gifts: _
            } = cached_view}} ->
            %{
              cached_view
              | session_id: cart.session_id,
                staff_id: cart.staff_id,
                branch_id: cart.branch_id,
                client_id: cart.client_id,
                fulfillment_type: cart.fulfillment_type,
                promo_gifts: cart.promo_gifts || %{},
                promo_code: cart.promo_code,
                pricing_source_key: nil,
                product_snapshot: nil,
                compiled_promotions: nil
            }

          _ ->
            cache_snapshot(unpriced_snapshot(cart, version, epoch))
        end
    end
  end

  defp fetch_and_recalculate(cart_id) do
    case CartOwnership.by_scope(cart_id) do
      {cart, version, epoch} -> recalculate_and_cache(cart, version, epoch)
      nil -> nil
    end
  end

  def refresh_and_cache(cart_id) do
    fetch_and_recalculate(cart_id)
  end

  def recalculate_and_cache(%Cart{} = cart) do
    {version, epoch} = CartOwnership.catalog_generation(cart.branch_id)
    recalculate_and_cache(cart, version, epoch)
  end

  def recalculate_and_cache(%Cart{} = cart, version, epoch) do
    cart |> unpriced_snapshot(version, epoch) |> cache_snapshot() |> CartPricing.apply()
  end

  def cache_snapshot(snapshot) do
    cache_put(snapshot.id, snapshot)
    snapshot
  end

  def unpriced_snapshot(%Cart{} = cart),
    do:
      cart.branch_id
      |> CartOwnership.catalog_generation()
      |> then(fn {version, epoch} -> unpriced_snapshot(cart, version, epoch) end)

  defp unpriced_snapshot(%Cart{} = cart, version, epoch) do
    cart = Repo.preload(cart, :items)
    revision = CartRevision.from_raw(cart, version, cart.items, epoch)
    cart_view = build_cart_view(cart)
    # Pruned rows leave a conservative token: checkout fails until refreshed.
    %{cart_view | catalog_version: version, revision: revision}
  end

  defp cache_get(key) do
    Cachex.get(@cache_store, key)
  catch
    :exit, _ -> {:error, :cache_unavailable}
  end

  defp cache_put(key, view) do
    if Repo.in_transaction?(),
      do: :ok,
      else: Cachex.put(@cache_store, key, view, expire: @cache_ttl)
  catch
    :exit, _ -> :ok
  end
end
