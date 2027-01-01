defmodule Delivest.Oms.Cart.Commands do
  import Ecto.Query, warn: false

  alias Delivest.Repo

  alias Delivest.Oms.Cart.Read

  alias Delivest.Oms.{
    Cart,
    CartLines,
    CartOwnership,
    CartPricing,
    CartView
  }

  @cache_store :cart_cache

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
    case Read.lookup_snapshot(opts) do
      nil when mode == :create -> create_snapshot(opts)
      snapshot -> {:ok, snapshot}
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
        {:ok, Read.cache_snapshot(Read.unpriced_snapshot(cart))}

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
             {:ok, Read.unpriced_snapshot(%{cart | promo_gifts: %{}})}
           end) do
      {:ok, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
    end
  end

  defdelegate owned_by_session?(cart_id, session_id), to: CartOwnership

  def add_item(cart_id, product_id, quantity \\ 1, modifiers \\ nil)
      when is_integer(quantity) and quantity > 0 do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, item} <- CartLines.insert_item(cart, product_id, quantity, modifiers) do
      {:ok, item, Read.recalculate_and_cache(cart)}
    end
  end

  def add_item_with_feedback(cart_id, product_id, quantity, modifiers)
      when is_integer(quantity) and quantity > 0 do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, item} <- CartLines.insert_item_with_feedback(cart, product_id, quantity, modifiers) do
      {:ok, item, Read.recalculate_and_cache(cart)}
    end
  end

  def add_item_for_session(cart_id, product_id, quantity, modifiers, session_id, pricing \\ [])
      when is_integer(quantity) and quantity > 0 do
    with {:ok, {item, snapshot}} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, item} <- CartLines.insert_item(cart, product_id, quantity, modifiers),
                  do: {:ok, {item, Read.unpriced_snapshot(cart)}}
           end) do
      {:ok, item, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
    end
  end

  def add_star_item(cart_id, product_id, quantity \\ 1)
      when is_integer(quantity) and quantity > 0 do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, item} <- CartLines.insert_star_item(cart, product_id, quantity) do
      {:ok, item, Read.recalculate_and_cache(cart)}
    end
  end

  def add_star_item_for_session(cart_id, product_id, quantity, session_id, pricing \\ [])
      when is_integer(quantity) and quantity > 0 do
    add_star_item_for_session(cart_id, product_id, quantity, session_id, nil, pricing)
  end

  def add_star_item_for_session(cart_id, product_id, quantity, session_id, client_id, pricing)
      when is_integer(quantity) and quantity > 0 do
    with {:ok, {item, snapshot}} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with :ok <- authorize_client(cart, client_id),
                  {:ok, item} <- CartLines.insert_star_item(cart, product_id, quantity),
                  do: {:ok, {item, Read.unpriced_snapshot(cart)}}
           end) do
      {:ok, item, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
    end
  end

  def replace_item(cart_id, key, modifiers) do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found},
         {:ok, _item} <- CartLines.swap_item(cart, key, modifiers) do
      {:ok, Read.recalculate_and_cache(cart)}
    end
  end

  def replace_item_for_session(cart_id, key, modifiers, session_id, pricing \\ []) do
    with {:ok, snapshot} <-
           CartOwnership.mutate(cart_id, {:session, session_id}, fn cart ->
             with {:ok, _item} <- CartLines.swap_item(cart, key, modifiers),
                  do: {:ok, Read.unpriced_snapshot(cart)}
           end) do
      {:ok, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
    end
  end

  def add_items(cart_id, lines) do
    with %Cart{} = cart <- Repo.get(Cart, cart_id) || {:error, :cart_not_found} do
      CartLines.append_lines(cart, lines)

      {:ok, Read.recalculate_and_cache(cart)}
    end
  end

  @doc false
  def add_items_for_session(cart_id, session_id, load_lines, pricing \\ []) do
    add_items_owned(cart_id, {:session, session_id}, load_lines, pricing)
  end

  @doc false
  def add_items_owned(cart_id, scope, load_lines, pricing \\ [], client_id \\ nil) do
    with {:ok, snapshot} <-
           CartOwnership.mutate(cart_id, scope, fn cart ->
             with :ok <- authorize_client(cart, client_id),
                  {:ok, lines} <- load_lines.() do
               CartLines.append_lines(cart, lines)
               {:ok, Read.unpriced_snapshot(cart)}
             end
           end) do
      {:ok, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
    end
  end

  @doc "Repeats owned lines and returns skip reasons from the same catalog selection used to insert."
  def add_items_owned_with_report(cart_id, scope, load_lines, pricing, client_id) do
    with {:ok, {snapshot, report}} <-
           CartOwnership.mutate(cart_id, scope, fn cart ->
             with :ok <- authorize_client(cart, client_id),
                  {:ok, lines} <- load_lines.() do
               report = CartLines.append_lines_with_report(cart, lines)
               {:ok, {Read.unpriced_snapshot(cart), report}}
             end
           end) do
      {:ok, CartPricing.apply(Read.cache_snapshot(snapshot), pricing), report}
    end
  end

  defp authorize_client(_cart, nil), do: :ok
  defp authorize_client(%Cart{client_id: nil}, _client_id), do: :ok
  defp authorize_client(%Cart{client_id: client_id}, client_id), do: :ok
  defp authorize_client(_cart, _client_id), do: {:error, :cart_not_found}

  def remove_item(cart_id, key, opts \\ []) do
    status = CartLines.remove(cart_id, key, !!Keyword.get(opts, :all, false))

    case status do
      {:ok, result} ->
        cart_view = Read.refresh_and_cache(cart_id)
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
               {:ok, {status, Read.unpriced_snapshot(cart)}}
             end
           end) do
      {:ok, status, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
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

  def update_context(cart_id, attrs) do
    case Repo.get(Cart, cart_id) do
      %Cart{} = cart ->
        cart
        |> Cart.context_changeset(attrs)
        |> Repo.update()
        |> case do
          {:ok, updated} -> {:ok, Read.recalculate_and_cache(updated)}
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
               {:ok, updated} -> {:ok, Read.unpriced_snapshot(updated)}
               error -> error
             end
           end) do
      {:ok, CartPricing.apply(Read.cache_snapshot(snapshot), pricing)}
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
            cart_view = Read.refresh_and_cache(updated_cart.id)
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
end
