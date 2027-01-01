defmodule Delivest.Oms.Carts do
  import Ecto.Query, warn: false

  alias Delivest.{Repo, Net}
  alias Delivest.Identity.Branch
  alias Delivest.Net.Modifiers
  alias Delivest.Net.ComboAvailability

  alias Delivest.Oms.{
    Cart,
    CartItem,
    CartLines,
    CartOwnership,
    CartPricing,
    CartRevision,
    CartView,
    OrderRepeat
  }

  @cache_store :cart_cache
  @cache_ttl :timer.hours(2)

  defdelegate star_key(), to: CartLines
  defdelegate item_key(product_id, modifier_key), to: CartLines
  defdelegate parse_item_key(key), to: CartLines

  def get_or_create_cart(opts) when is_list(opts) do
    with {:ok, snapshot} <- lookup_or_create(opts, :create),
         do: {:ok, CartPricing.apply(snapshot)}
  end

  def session_cart(opts, client_id, mode, pricing) do
    with {:ok, %CartView{} = snapshot} <- lookup_or_create(opts, mode) do
      if snapshot.client_id == client_id do
        {:ok, CartPricing.apply(snapshot, pricing)}
      else
        update_context_for_session(
          snapshot.id,
          %{client_id: client_id},
          Keyword.fetch!(opts, :session_id),
          pricing
        )
      end
    end
  end

  defp lookup_or_create(opts, mode) do
    case lookup_snapshot(opts) do
      nil when mode == :create -> create_snapshot(opts)
      snapshot -> {:ok, snapshot}
    end
  end

  def get_cart(opts) when is_list(opts), do: price_if_present(lookup_snapshot(opts))

  defp price_if_present(nil), do: nil
  defp price_if_present(snapshot), do: CartPricing.apply(snapshot)

  defp lookup_snapshot(opts) do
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

  def create_cart(attrs) when is_map(attrs) or is_list(attrs) do
    with {:ok, snapshot} <- create_snapshot(attrs), do: {:ok, CartPricing.apply(snapshot)}
  end

  defp create_snapshot(attrs) do
    attrs = Map.new(attrs)

    %Cart{}
    |> Cart.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, %Cart{} = cart} ->
        {:ok, cache_snapshot(unpriced_snapshot(cart))}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  def clear_cart(cart_id) do
    clear_cart_owned(cart_id, :any, [])
  end

  def clear_cart_for_session(cart_id, session_id, pricing \\ []),
    do: clear_cart_owned(cart_id, {:session, session_id}, pricing)

  defp clear_cart_owned(cart_id, scope, pricing) do
    with {:ok, snapshot} <-
           CartOwnership.mutate(cart_id, scope, fn cart ->
             CartLines.clear(cart.id)
             {:ok, unpriced_snapshot(%{cart | promo_gifts: %{}})}
           end) do
      {:ok, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  defdelegate owned_by_session?(cart_id, session_id), to: CartOwnership

  def add_item(cart_id, product_id, quantity \\ 1, modifiers \\ nil)
      when is_integer(quantity) and quantity > 0 do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, item} <- CartLines.insert_item(cart, product_id, quantity, modifiers) do
      {:ok, item, recalculate_and_cache(cart)}
    end
  end

  def add_item_for_session(cart_id, product_id, quantity, modifiers, session_id, pricing \\ [])
      when is_integer(quantity) and quantity > 0 do
    with {:ok, {item, snapshot}} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, item} <- CartLines.insert_item(cart, product_id, quantity, modifiers),
                  do: {:ok, {item, unpriced_snapshot(cart)}}
           end) do
      {:ok, item, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  def add_star_item(cart_id, product_id, quantity \\ 1)
      when is_integer(quantity) and quantity > 0 do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, item} <- CartLines.insert_star_item(cart, product_id, quantity) do
      {:ok, item, recalculate_and_cache(cart)}
    end
  end

  def add_star_item_for_session(cart_id, product_id, quantity, session_id, pricing \\ [])
      when is_integer(quantity) and quantity > 0 do
    with {:ok, {item, snapshot}} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, item} <- CartLines.insert_star_item(cart, product_id, quantity),
                  do: {:ok, {item, unpriced_snapshot(cart)}}
           end) do
      {:ok, item, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  def replace_item(cart_id, key, modifiers) do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, _item} <- CartLines.swap_item(cart, key, modifiers) do
      {:ok, recalculate_and_cache(cart)}
    end
  end

  def replace_item_for_session(cart_id, key, modifiers, session_id, pricing \\ []) do
    with {:ok, snapshot} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, _item} <- CartLines.swap_item(cart, key, modifiers),
                  do: {:ok, unpriced_snapshot(cart)}
           end) do
      {:ok, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  def add_items(cart_id, lines) do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found} do
      CartLines.append_lines(cart, lines)

      {:ok, recalculate_and_cache(cart)}
    end
  end

  defdelegate repeat_order_for_session(cart_id, session_id, client_id, order_id, pricing \\ []),
    to: OrderRepeat,
    as: :run_for_session

  @doc false
  def add_items_for_session(cart_id, session_id, load_lines, pricing \\ []) do
    with {:ok, snapshot} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, lines} <- load_lines.() do
               CartLines.append_lines(cart, lines)
               {:ok, unpriced_snapshot(cart)}
             end
           end) do
      {:ok, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  def remove_item(cart_id, key, opts \\ []) do
    status = CartLines.remove(cart_id, key, !!Keyword.get(opts, :all, false))

    case status do
      {:ok, result} ->
        cart_view = refresh_and_cache(cart_id)
        {:ok, result, cart_view}

      error ->
        error
    end
  end

  def remove_item_for_session(cart_id, key, opts, session_id, pricing \\ []) do
    with {:ok, {status, snapshot}} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, status} <-
                    CartLines.remove_for_session(cart, key, Keyword.get(opts, :all, false)) do
               {:ok, {status, unpriced_snapshot(cart)}}
             end
           end) do
      {:ok, status, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  def delete_cart(%Cart{} = cart) do
    Repo.transaction(fn ->
      case Repo.delete(cart) do
        {:ok, deleted_cart} ->
          Cachex.del(@cache_store, deleted_cart.id)
          deleted_cart

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  def delete_cart(cart_id) when is_integer(cart_id) or is_binary(cart_id) do
    case Repo.get(Cart, cart_id) do
      %Cart{} = cart -> delete_cart(cart)
      nil -> {:error, :not_found}
    end
  end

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
      Net.Products.list_branch_cart_products_by_ids(cart.branch_id, product_ids,
        preload: [:media]
      )

    do_build_cart_view(cart, items, products_map)
  end

  defp do_build_cart_view(%Cart{} = cart, items, products_map) when is_list(items) do
    product_ids = Enum.map(items, & &1.product_id) |> Enum.uniq()
    groups = Modifiers.for_products(product_ids)
    unavailable_components = ComboAvailability.unavailable_component_ids(cart.branch_id, groups)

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
                     ComboAvailability.explicitly_selected?(item.modifiers, choices) and
                     ComboAvailability.selected_available?(
                       product_groups,
                       choices,
                       unavailable_components
                     ))

              if product.is_active && is_nil(product.deleted_at) && choices != :gone &&
                   combo_valid do
                price = product.price + Modifiers.price(choices)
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
    case Modifiers.resolve(groups, modifiers) do
      {:ok, choices} -> choices
      {:error, _reason} -> :gone
    end
  end

  def update_context(cart_id, attrs) do
    case Repo.get(Cart, cart_id) do
      %Cart{} = cart ->
        cart
        |> Cart.context_changeset(attrs)
        |> Repo.update()
        |> case do
          {:ok, updated} -> {:ok, recalculate_and_cache(updated)}
          error -> error
        end

      nil ->
        {:error, :cart_not_found}
    end
  end

  def update_context_for_session(cart_id, attrs, session_id, pricing \\ []) do
    with {:ok, snapshot} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             case cart |> Cart.context_changeset(attrs) |> Repo.update() do
               {:ok, updated} -> {:ok, unpriced_snapshot(updated)}
               error -> error
             end
           end) do
      {:ok, CartPricing.apply(cache_snapshot(snapshot), pricing)}
    end
  end

  def detach_cart(%CartView{id: cart_id}) do
    detach_cart(cart_id)
  end

  def detach_cart(%Cart{id: cart_id}) do
    detach_cart(cart_id)
  end

  def detach_cart(cart_id) when is_integer(cart_id) or is_binary(cart_id) do
    case Repo.get(Cart, cart_id) do
      %Cart{} = cart ->
        case cart |> Cart.changeset(%{session_id: nil, staff_id: nil}) |> Repo.update() do
          {:ok, updated_cart} ->
            cart_view = refresh_and_cache(updated_cart.id)
            {:ok, cart_view}

          {:error, changeset} ->
            {:error, changeset}
        end

      nil ->
        {:error, :not_found}
    end
  end

  # Checkout already holds the cart row lock and never consumes a repriced
  # detached view. Keep the public detach_cart/1 behavior intact.
  def detach_after_checkout(%CartView{id: cart_id}) do
    {count, _} =
      from(c in Cart, where: c.id == ^cart_id)
      |> Repo.update_all(
        set: [session_id: nil, staff_id: nil, updated_at: DateTime.utc_now(:second)]
      )

    if count == 1 do
      Cachex.del(@cache_store, cart_id)
      {:ok, :detached}
    else
      {:error, :cart_not_found}
    end
  end

  defp fetch_snapshot(cart_id, force?, loaded \\ :fetch) do
    loaded = if loaded == :fetch, do: CartOwnership.by_scope(cart_id), else: loaded

    case loaded do
      nil ->
        nil

      {cart, version, epoch} ->
        items =
          Repo.all(
            from ci in CartItem,
              where: ci.cart_id == ^cart_id,
              order_by: [asc: ci.inserted_at, asc: ci.id]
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
              promo_gifts: _
            } = cached_view}} ->
            %{
              cached_view
              | session_id: cart.session_id,
                promo_gifts: cart.promo_gifts || %{},
                promo_code: cart.promo_code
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

  defp refresh_and_cache(cart_id) do
    fetch_and_recalculate(cart_id)
  end

  defp recalculate_and_cache(%Cart{} = cart) do
    {version, epoch} = catalog_generation(cart.branch_id)
    recalculate_and_cache(cart, version, epoch)
  end

  defp catalog_generation(nil),
    do: {nil, Repo.one(from e in "storefront_epoch", select: field(e, :epoch))}

  defp catalog_generation(branch_id) do
    Repo.one(
      from b in Branch,
        where: b.id == ^branch_id,
        select: {b.catalog_version, fragment("(SELECT epoch FROM storefront_epoch)")}
    ) || catalog_generation(nil)
  end

  defp recalculate_and_cache(%Cart{} = cart, version, epoch) do
    cart |> unpriced_snapshot(version, epoch) |> cache_snapshot() |> CartPricing.apply()
  end

  defp cache_snapshot(snapshot) do
    cache_put(snapshot.id, snapshot)
    snapshot
  end

  def unpriced_snapshot(%Cart{} = cart),
    do:
      cart.branch_id
      |> catalog_generation()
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
