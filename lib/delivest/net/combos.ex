defmodule Delivest.Net.Combos do
  @moduledoc "Authoring of component choices belonging to a menu combo."

  import Ecto.Query

  alias Delivest.{Identity, Money, Relations, Repo}
  alias Delivest.Net.{Catalogs, Modifier, ModifierGroup, Product, ProductModifierGroup}
  alias Delivest.Net.SharedOwnership

  def load(nil), do: []

  def load(product_id) do
    from(link in ProductModifierGroup,
      join: group in ModifierGroup,
      on: group.id == link.group_id,
      where: link.product_id == ^product_id,
      order_by: link.position,
      preload: [group: {group, modifiers: ^from(m in Modifier, order_by: m.position)}]
    )
    |> Repo.all()
    |> Enum.map(fn link ->
      group = link.group

      %{
        name: group.name,
        required: group.min == 1,
        options:
          Enum.map(group.modifiers, fn modifier ->
            %{
              component_product_id: modifier.component_product_id,
              price: Money.input(modifier.price)
            }
          end)
      }
    end)
  end

  def options(branch_id, product_id) do
    branch_id
    |> eligible_products(product_id)
    |> Enum.map(&{&1.name, &1.id})
  end

  def candidates(branch_id, product_id) do
    branch_id
    |> eligible_products(product_id)
    |> Repo.preload(:category)
  end

  defp eligible_products(branch_id, product_id) do
    Product
    |> join(:inner, [p], c in Delivest.Net.Category, on: c.id == p.category_id)
    |> where(
      [p, c],
      p.id in subquery(Relations.branch_targets_query("Product", [branch_id])) and
        c.id in subquery(Relations.branch_targets_query("Category", [branch_id])) and
        p.is_active and is_nil(p.deleted_at) and c.is_active
    )
    |> Repo.all()
    |> Enum.reject(&(&1.is_combo or &1.id == product_id))
    |> Enum.sort_by(&{&1.name, &1.id})
  end

  @doc "Replaces the private groups of a combo inside the product save transaction."
  def replace(staff, %Product{is_combo: true} = product, branch_id, groups) do
    edit(staff, product, branch_id, fn current ->
      with {:ok, normalized} <- validate(groups, branch_id, current.id) do
        if same_groups?(current.id, normalized) do
          {:ok, :unchanged}
        else
          write_groups(current, normalized)
        end
      end
    end)
  end

  def replace(_staff, %Product{}, _branch_id, []), do: {:ok, :unchanged}
  def replace(_staff, %Product{}, _branch_id, _groups), do: {:error, :combo_not_enabled}

  @doc "Reports a semantic combo change using the same validation as replace/4."
  def changed?(%Product{is_combo: true} = product, branch_id, groups) do
    with {:ok, normalized} <- validate(groups, branch_id, product.id) do
      {:ok, not same_groups?(product.id, normalized)}
    end
  end

  def changed?(%Product{is_combo: false}, _branch_id, []), do: {:ok, false}
  def changed?(%Product{is_combo: false}, _branch_id, _groups), do: {:error, :combo_not_enabled}

  def clear(staff, %Product{is_combo: true} = product, branch_id) do
    edit(staff, product, branch_id, fn current -> write_groups(current, []) end)
  end

  # ProductEditor owns version bumps and publication for its outer transaction.
  defp edit(staff, product, branch_id, fun) do
    if Repo.in_transaction?() do
      with {:ok, {saved, _ids}} <- edit_locked(staff, product, branch_id, fun), do: {:ok, saved}
    else
      Repo.transact(fn ->
        with {:ok, {_saved, ids}} = result <- edit_locked(staff, product, branch_id, fun) do
          Catalogs.bump_versions(ids)
          result
        end
      end)
      |> case do
        {:ok, {saved, ids}} ->
          Catalogs.invalidate_menu_caches(ids)
          {:ok, saved}

        error ->
          error
      end
    end
  end

  defp edit_locked(staff, product, branch_id, fun) do
    {current, ids} = SharedOwnership.current!(product)
    SharedOwnership.lock_branches!(ids)

    with true <- branch_id in ids,
         :ok <- SharedOwnership.authorize(Identity.fresh_staff(staff), "products.update", ids),
         {:ok, saved} <- fun.(current) do
      if saved == :unchanged, do: {:ok, {current, []}}, else: {:ok, {saved, ids}}
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  defp same_groups?(product_id, groups) do
    current = load(product_id)

    projected =
      Enum.map(groups, fn group ->
        %{
          name: group.name,
          required: group.required,
          options:
            Enum.map(group.options, fn option ->
              %{
                component_product_id: option.component_product_id,
                price: Money.input(option.price)
              }
            end)
        }
      end)

    current == projected
  end

  defp write_groups(product, normalized) do
    old_ids =
      Repo.all(
        from(link in ProductModifierGroup,
          where: link.product_id == ^product.id,
          select: link.group_id
        )
      )

    Repo.delete_all(from(link in ProductModifierGroup, where: link.product_id == ^product.id))

    Enum.each(old_ids, fn group_id ->
      unless Repo.exists?(from(link in ProductModifierGroup, where: link.group_id == ^group_id)) do
        Repo.delete_all(from(m in Modifier, where: m.group_id == ^group_id))
        Repo.delete_all(from(g in ModifierGroup, where: g.id == ^group_id))
      end
    end)

    save_in_order(normalized, product, &write_group/3)
  end

  defp write_group(group, position, product) do
    with {:ok, saved_group} <-
           %ModifierGroup{}
           |> ModifierGroup.changeset(%{
             name: group.name,
             min: if(group.required, do: 1, else: 0),
             max: 1,
             position: position
           })
           |> Repo.insert(),
         {:ok, _} <-
           Repo.insert(%ProductModifierGroup{
             product_id: product.id,
             group_id: saved_group.id,
             position: position
           }),
         {:ok, _} <- save_in_order(group.options, saved_group, &write_option/3) do
      {:ok, saved_group}
    end
  end

  defp write_option(option, position, group) do
    %Modifier{}
    |> Modifier.changeset(%{
      group_id: group.id,
      name: option.name,
      component_product_id: option.component_product_id,
      price: option.price,
      max_quantity: 1,
      position: position
    })
    |> Repo.insert()
  end

  defp save_in_order(items, parent, write) do
    items
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, parent}, fn {item, position}, result ->
      case write.(item, position, parent) do
        {:ok, _} -> {:cont, result}
        {:error, _} -> {:halt, {:error, :invalid_combo}}
      end
    end)
  end

  defp validate(groups, branch_id, product_id) when is_list(groups) and groups != [] do
    available = options(branch_id, product_id) |> Map.new(fn {name, id} -> {id, name} end)

    Enum.reduce_while(groups, {:ok, []}, fn group, {:ok, acc} ->
      with %{} <- group,
           name when is_binary(name) <- field(group, :name, ""),
           name = String.trim(name),
           true <- name != "" and String.length(name) <= 100,
           options when is_list(options) and options != [] <- field(group, :options, []),
           {:ok, resolved} <- validate_options(options, available) do
        required = field(group, :required, false) in [true, "true", "on", "1"]
        {:cont, {:ok, acc ++ [%{name: name, required: required, options: resolved}]}}
      else
        _ -> {:halt, {:error, :invalid_combo}}
      end
    end)
  end

  defp validate(_groups, _branch_id, _product_id), do: {:error, :invalid_combo}

  defp validate_options(options, available) do
    result =
      Enum.reduce_while(options, {:ok, []}, fn option, {:ok, acc} ->
        with %{} <- option,
             id = field(option, :component_product_id, nil),
             name when is_binary(name) <- Map.get(available, id),
             {:ok, price} <- Money.parse(field(option, :price, "0")),
             true <- price >= 0 do
          {:cont, {:ok, acc ++ [%{component_product_id: id, name: name, price: price}]}}
        else
          _ -> {:halt, {:error, :invalid_combo}}
        end
      end)

    case result do
      {:ok, parsed} ->
        if Enum.uniq_by(parsed, & &1.component_product_id) == parsed,
          do: result,
          else: {:error, :invalid_combo}

      error ->
        error
    end
  end

  defp field(attrs, key, default),
    do: Map.get(attrs, Atom.to_string(key), Map.get(attrs, key, default))
end
