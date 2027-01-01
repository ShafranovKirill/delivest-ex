defmodule Delivest.Oms.CartLines do
  @moduledoc false

  import Ecto.Query

  alias Delivest.{Net, Repo}
  alias Delivest.Net.{ComboAvailability, Modifiers}
  alias Delivest.Oms.{Cart, CartItem}

  @star_key "star:"

  def clear(cart_id) do
    Repo.delete_all(from(ci in CartItem, where: ci.cart_id == ^cart_id))
    Repo.update_all(from(c in Cart, where: c.id == ^cart_id), set: [promo_gifts: %{}])
  end

  def remove(cart_id, key, all?) do
    {product_id, modifier_key} = parse_item_key(key)
    remove(cart_id, product_id, modifier_key, all?)
  end

  def remove_for_session(cart, key, all?) do
    {product_id, modifier_key} = parse_item_key(key)

    case Ecto.UUID.cast(product_id) do
      {:ok, uuid} -> remove(cart.id, uuid, modifier_key, all?)
      :error -> {:error, :not_found}
    end
  end

  defp remove(cart_id, product_id, modifier_key, all?) do
    from(ci in CartItem,
      where:
        ci.cart_id == ^cart_id and ci.product_id == ^product_id and
          ci.modifier_key == ^modifier_key
    )
    |> remove_item_rows(all?)
  end

  def insert_item(cart, product_id, quantity, modifiers) do
    with {:ok, product_uuid} <- available_product(product_id, cart.branch_id),
         {:ok, choices} <- choose(product_uuid, cart.branch_id, modifiers) do
      upsert_item(cart.id, product_uuid, quantity, choices)
    end
  end

  # Staff receives group errors from the same catalog and stop snapshot used
  # to validate the insertion. The ordinary cart command keeps its v1 errors.
  def insert_item_with_feedback(cart, product_id, quantity, modifiers) do
    with {:ok, product_uuid} <- available_product(product_id, cart.branch_id),
         {:ok, choices} <- choose(product_uuid, cart.branch_id, modifiers, true) do
      upsert_item(cart.id, product_uuid, quantity, choices)
    end
  end

  def insert_star_item(cart, product_id, quantity) do
    with {:ok, product_uuid} <- available_product(product_id, cart.branch_id),
         :ok <- star_product(product_uuid, cart.branch_id) do
      upsert_item(cart.id, product_uuid, quantity, [], @star_key)
    end
  end

  def star_key, do: @star_key

  defp star_product(product_id, branch_id) do
    with true <- Delivest.Loyalty.shop_enabled?(branch_id),
         %{stars_price: price} when is_integer(price) and price > 0 <-
           Repo.get(Delivest.Net.Product, product_id) do
      :ok
    else
      _ -> {:error, :stars_unavailable}
    end
  end

  def swap_item(cart, key, modifiers) do
    {product_part, modifier_key} = parse_item_key(key)

    with {:ok, product_uuid} <- available_product(product_part, cart.branch_id),
         {:ok, choices} <- choose(product_uuid, cart.branch_id, modifiers),
         %CartItem{} = old <-
           Repo.get_by(CartItem,
             cart_id: cart.id,
             product_id: product_uuid,
             modifier_key: modifier_key
           ) || {:error, :item_not_found} do
      swap_choices(old, choices)
    end
  end

  defp swap_choices(%CartItem{} = old, choices) do
    new_key = Modifiers.key(choices)

    cond do
      new_key == old.modifier_key ->
        {:ok, old}

      old.quantity > 1 ->
        in_transaction(fn ->
          old |> Ecto.Changeset.change(quantity: old.quantity - 1) |> Repo.update!()
          upsert_item!(old.cart_id, old.product_id, 1, choices)
        end)

      existing_item?(old, new_key) ->
        in_transaction(fn ->
          Repo.delete!(old)
          upsert_item!(old.cart_id, old.product_id, old.quantity, choices)
        end)

      true ->
        old
        |> Ecto.Changeset.change(
          modifiers: Enum.map(choices, &%{"id" => &1.id, "quantity" => &1.quantity}),
          modifier_key: new_key
        )
        |> Repo.update()
    end
  end

  defp existing_item?(old, modifier_key) do
    Repo.exists?(
      from(ci in CartItem,
        where:
          ci.cart_id == ^old.cart_id and ci.product_id == ^old.product_id and
            ci.modifier_key == ^modifier_key
      )
    )
  end

  defp upsert_item!(cart_id, product_id, quantity, choices) do
    case upsert_item(cart_id, product_id, quantity, choices) do
      {:ok, item} -> item
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp in_transaction(fun) do
    case Repo.transaction(fun) do
      {:ok, item} -> {:ok, item}
      {:error, reason} -> {:error, reason}
    end
  end

  def append_lines(cart, lines) do
    append_lines_with_report(cart, lines)
    :ok
  end

  def append_lines_with_report(cart, lines) do
    valid =
      for line <- lines,
          {id, quantity, selection} = line_parts(line),
          {:ok, uuid} <- [Ecto.UUID.cast(id)],
          do: {uuid, quantity, selection}

    %{
      available: available,
      stopped: stopped,
      groups: groups,
      modifier_stops: modifier_stops,
      unavailable: unavailable
    } = Net.cart_repeat_catalog(cart.branch_id, valid)

    {added_quantity, skipped} =
      Enum.reduce(valid, {0, []}, fn {id, quantity, selection}, {added, skipped} ->
        reason =
          cond do
            MapSet.member?(stopped, id) -> :product_stopped
            not Map.has_key?(available, id) -> :product_unavailable
            true -> nil
          end

        result =
          if reason do
            {:error, reason}
          else
            resolve_choices(
              available[id],
              Map.get(groups, id, []),
              selection,
              modifier_stops,
              unavailable
            )
          end

        case result do
          {:ok, choices} ->
            case upsert_item(cart.id, id, quantity, choices) do
              {:ok, _item} -> {added + quantity, skipped}
              {:error, reason} -> {added, [%{product_id: id, reason: reason} | skipped]}
            end

          {:error, reason} ->
            {added, [%{product_id: id, reason: reason} | skipped]}
        end
      end)

    %{added_quantity: added_quantity, skipped: Enum.reverse(skipped)}
  end

  defp line_parts({product_id, quantity}), do: {product_id, quantity, nil}
  defp line_parts({product_id, quantity, modifiers}), do: {product_id, quantity, modifiers}

  defp choose(_product_id, _branch_id, :as_sold), do: {:ok, []}

  defp choose(product_id, branch_id, modifiers),
    do: choose(product_id, branch_id, modifiers, false)

  defp choose(_product_id, _branch_id, :as_sold, _feedback?), do: {:ok, []}

  defp choose(product_id, branch_id, modifiers, feedback?) do
    groups = Map.get(Modifiers.for_products([product_id]), product_id, [])
    stopped = if branch_id, do: Modifiers.stopped_ids(branch_id), else: MapSet.new()
    product = Repo.get(Net.Product, product_id)

    unavailable =
      if product && product.is_combo && branch_id,
        do: ComboAvailability.unavailable_component_ids(branch_id, %{product_id => groups}),
        else: MapSet.new()

    result = resolve_choices(product && product.is_combo, groups, modifiers, stopped, unavailable)

    case {feedback?, result} do
      {true, {:error, reason}} ->
        effective_stops =
          if product && product.is_combo do
            Enum.reduce(groups, stopped, fn group, acc ->
              Enum.reduce(group.modifiers, acc, fn modifier, inner ->
                if MapSet.member?(unavailable, modifier.component_product_id),
                  do: MapSet.put(inner, modifier.id),
                  else: inner
              end)
            end)
          else
            stopped
          end

        picked = List.wrap(modifiers)

        errors =
          Map.new(groups, fn group ->
            ids = MapSet.new(group.modifiers, & &1.id)
            selected = Enum.filter(picked, &MapSet.member?(ids, &1))

            error =
              case Modifiers.resolve([group], selected, effective_stops) do
                {:ok, _} -> nil
                {:error, code} -> code
              end

            {group.id, error}
          end)

        {:error, {:modifier_validation, reason, errors}}

      _ ->
        result
    end
  end

  defp resolve_choices(_, _, :as_sold, _, _), do: {:ok, []}

  defp resolve_choices(combo?, groups, modifiers, stopped, unavailable) do
    cond do
      combo? && not ComboAvailability.valid_groups?(groups) ->
        {:error, :product_unavailable}

      true ->
        stopped =
          if combo? do
            Enum.reduce(groups, stopped, fn group, acc ->
              Enum.reduce(group.modifiers, acc, fn modifier, inner ->
                if MapSet.member?(unavailable, modifier.component_product_id),
                  do: MapSet.put(inner, modifier.id),
                  else: inner
              end)
            end)
          else
            stopped
          end

        case {groups, modifiers} do
          {[], selection} when selection in [nil, []] ->
            {:ok, []}

          {[], _selection} ->
            {:error, :modifier_unavailable}

          _ ->
            case Modifiers.resolve(groups, modifiers, stopped) do
              {:ok, choices} = result ->
                if combo? &&
                     (not ComboAvailability.explicitly_selected?(modifiers, choices) or
                        not ComboAvailability.selected_available?(groups, choices, unavailable)),
                   do: {:error, :modifiers_required},
                   else: result

              error ->
                error
            end
        end
    end
  end

  def item_key(product_id, ""), do: product_id
  def item_key(product_id, modifier_key), do: product_id <> "~" <> modifier_key

  def parse_item_key(key) when is_binary(key) do
    case String.split(key, "~", parts: 2) do
      [product_id, modifier_key] -> {product_id, modifier_key}
      [product_id] -> {product_id, ""}
    end
  end

  defp stopped?(nil, _product_id), do: false
  defp stopped?(branch_id, product_id), do: Net.Stops.stopped?(branch_id, product_id)

  defp available_product(product_id, branch_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(product_id),
         true <- Net.product_available_in_branch?(uuid, branch_id),
         false <- stopped?(branch_id, uuid) do
      {:ok, uuid}
    else
      _ -> {:error, :product_unavailable}
    end
  end

  defp upsert_item(cart_id, product_id, quantity, choices, key \\ nil) do
    now = DateTime.utc_now(:second)

    increment =
      from(ci in CartItem,
        where: ci.quantity + ^quantity <= ^CartItem.max_quantity(),
        update: [inc: [quantity: ^quantity], set: [updated_at: ^now]]
      )

    %CartItem{}
    |> CartItem.changeset(%{
      cart_id: cart_id,
      product_id: product_id,
      quantity: quantity,
      modifiers: Enum.map(choices, &%{"id" => &1.id, "quantity" => &1.quantity}),
      modifier_key: key || Modifiers.key(choices)
    })
    |> Repo.insert(
      on_conflict: increment,
      conflict_target: [:cart_id, :product_id, :modifier_key],
      stale_error_field: :quantity
    )
    |> case do
      {:error, %Ecto.Changeset{errors: [quantity: _error]}} ->
        {:error, :quantity_limit_exceeded}

      result ->
        result
    end
  end

  defp remove_item_rows(query, true) do
    case Repo.delete_all(query) do
      {0, _} -> {:error, :not_found}
      {_, _} -> {:ok, :deleted}
    end
  end

  defp remove_item_rows(query, false) do
    case Repo.update_all(from(ci in query, where: ci.quantity > 1), inc: [quantity: -1]) do
      {1, _} -> {:ok, :updated}
      {0, _} -> remove_item_rows(query, true)
    end
  end
end
