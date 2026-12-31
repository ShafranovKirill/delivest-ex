defmodule Delivest.Net.Categories do
  import Ecto.Query

  alias Delivest.{Repo, Identity, Relations}
  alias Delivest.Net.{Category, Neighbors, Product}
  alias Delivest.Net.SharedOwnership
  alias Delivest.Identity.Staff
  alias Delivest.Audit

  @spec list_category_for_branch(binary(), keyword()) :: [Category.t()]
  def list_category_for_branch(branch_id, _opts \\ []) do
    products_query =
      from p in Delivest.Net.Product,
        join: r in subquery(Relations.edges("Product")),
        on:
          r.to_id == p.id and
            r.from_id == ^branch_id,
        where: p.is_active == true and is_nil(p.deleted_at),
        order_by: [asc_nulls_last: p.order, asc: p.name],
        preload: [:media]

    Category
    |> where([c], c.id in subquery(Relations.branch_membership_query("Category", branch_id)))
    |> where([c], c.is_active == true)
    |> order_by([c], asc: c.order, asc: c.id)
    |> preload(products: ^products_query)
    |> Repo.all()
  end

  def list_branch_categories(branch_id) do
    Category
    |> where([c], c.id in subquery(Relations.branch_membership_query("Category", branch_id)))
    |> order_by([c], asc: c.order, asc: c.id)
    |> Repo.all()
  end

  @spec list_staff_categories_for_branch(Staff.t(), binary(), keyword()) ::
          [Category.t()] | {:error, :forbidden}
  def list_staff_categories_for_branch(staff, branch_id, opts \\ []) do
    staff = Identity.fresh_staff(staff)

    if Relations.uuid(branch_id) == {:ok, branch_id} and
         Identity.authorize(staff, "categories.read", branch_id) == :ok do
      Category
      |> join(:inner, [c], owners in subquery(Relations.owners_query("Category")),
        on: owners.id == c.id
      )
      |> select_merge([c, owners], %{owner_snapshot: owners.owner_ids})
      |> where([c, owners], type(^branch_id, :binary_id) in owners.owner_ids)
      |> order_by([c], asc: c.order, asc: c.id)
      |> maybe_preload_query(opts)
      |> Repo.all()
    else
      {:error, :forbidden}
    end
  end

  @spec get_category(binary(), keyword()) :: {:ok, Category.t()} | {:error, :not_found}
  def get_category(id, opts \\ []) do
    case Repo.get(Category, id) do
      nil ->
        {:error, :not_found}

      category ->
        category = maybe_preload_category(category, opts)
        {:ok, category}
    end
  end

  @spec create_category(Staff.t(), binary(), map()) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def create_category(staff, branch_id, attrs) do
    result =
      Delivest.Net.Catalogs.audit_transaction(
        fn -> persist_create(staff, branch_id, attrs) end,
        staff,
        "category.created",
        branch_id: branch_id
      )

    if match?({:ok, _}, result), do: invalidate_menu_cache(branch_id)
    result
  end

  defp persist_create(staff, branch_id, attrs) do
    Repo.transaction(fn ->
      SharedOwnership.lock_branches!([branch_id])

      with :ok <- Identity.authorize(Identity.fresh_staff(staff), "categories.create", branch_id),
           {:ok, category} <-
             %Category{}
             |> Category.changeset(Map.drop(attrs, ["order", :order]))
             |> Ecto.Changeset.put_change(:order, calculate_next_order(branch_id))
             |> Repo.insert(),
           {:ok, _} <-
             Relations.command(Relations.Context.creator(Repo, staff, branch_id, category.id), %{
               key: :branch_categories,
               from: branch_id,
               to: category.id,
               action: {:attach, :preserve}
             }) do
        Delivest.Net.Catalogs.bump_versions([branch_id])
        category
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def find_or_create_category_by_name(staff, branch_id, name) do
    Repo.transaction(fn ->
      case import_category(staff, branch_id, name) do
        {:created, category} ->
          case Audit.record(staff, "category.created", category,
                 branch_id: branch_id,
                 publish: false
               ) do
            {:ok, event} ->
              Repo.after_commit(
                {:audit_event, event.id},
                event,
                fn _, latest -> latest end,
                &Audit.publish/1
              )

              invalidate_menu_cache(branch_id)
              category

            {:error, reason} ->
              Repo.rollback(reason)
          end

        {:ok, category} ->
          category

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  @doc false
  def import_category(staff, branch_id, name) when is_binary(name) do
    name = String.trim(name)

    if name == "" do
      {:ok, nil}
    else
      existing =
        Category
        |> where([c], c.id in subquery(Relations.branch_membership_query("Category", branch_id)))
        |> where([c], fragment("lower(?) = lower(?)", c.name, ^name))
        |> Repo.one()

      case existing do
        %Category{} = cat ->
          {:ok, cat}

        nil ->
          persist_create(staff, branch_id, %{"name" => name, "is_active" => true})
          |> case do
            {:ok, category} -> {:created, category}
            error -> error
          end
      end
    end
  end

  def import_category(_staff, _branch_id, _), do: {:ok, nil}

  def update_category(staff, %Category{} = category, attrs) do
    Delivest.Net.Catalogs.audit_transaction(
      fn ->
        change_category(staff, category, "categories.update", [], fn current, _owners ->
          current |> Category.changeset(Map.drop(attrs, ["order", :order])) |> Repo.update()
        end)
      end,
      staff,
      "category.updated"
    )
  end

  def delete_category(staff, %Category{} = category) do
    Delivest.Net.Catalogs.audit_transaction(
      fn ->
        Repo.transaction(fn ->
          # Lock products before the category, matching product edits. The FK SET NULL
          # changes these products even when their owners differ from the category's.
          product_ids =
            Repo.all(
              from p in Product,
                where: p.category_id == ^category.id,
                order_by: p.id,
                select: p.id,
                lock: "FOR UPDATE"
            )

          {current, owners} = SharedOwnership.current!(category)

          if category_product_ids(current.id) != product_ids, do: Repo.rollback(:conflict)

          product_ownership =
            Repo.all(
              from r in subquery(Relations.edges("Product")),
                where: r.to_id in ^product_ids,
                select: {r.to_id, r.from_id}
            )

          product_owners = product_ownership |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
          owned_product_ids = product_ownership |> Enum.map(&elem(&1, 0)) |> MapSet.new()

          has_unowned_product? =
            Enum.any?(product_ids, &(not MapSet.member?(owned_product_ids, &1)))

          affected = Enum.uniq(owners ++ product_owners) |> Enum.sort()
          SharedOwnership.lock_branches!(affected)
          staff = Identity.fresh_staff(staff)

          with :ok <- SharedOwnership.authorize(staff, "categories.delete", owners),
               true <-
                 product_owners == [] or
                   SharedOwnership.authorize(staff, "products.update", product_owners) == :ok,
               true <- not has_unowned_product? or Identity.can?(staff, "admin"),
               {:ok, deleted} <- Repo.delete(current) do
            Delivest.Net.Catalogs.bump_versions(affected)
            {deleted, affected}
          else
            false -> Repo.rollback(:forbidden)
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
        |> case do
          {:ok, {deleted, affected}} ->
            Delivest.Net.Catalogs.invalidate_menu_caches(affected)
            {:ok, deleted}

          error ->
            error
        end
      end,
      staff,
      "category.deleted"
    )
  end

  defp category_product_ids(category_id) do
    Repo.all(
      from p in Product, where: p.category_id == ^category_id, order_by: p.id, select: p.id
    )
  end

  def update_category_order(staff, %Category{} = category, branch_id, {above, below}) do
    change_category(staff, category, "categories.update", [above, below], fn current, owners ->
      with true <- branch_id in owners,
           {:ok, a, b} <-
             Neighbors.orders(list_branch_categories(branch_id), current.id, above, below) do
        current |> Ecto.Changeset.change(order: calculate_new_order(a, b)) |> Repo.update()
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  def update_category_order(_, _, _, _), do: {:error, :forbidden}

  defp change_category(staff, category, permission, neighbors, change) do
    Repo.transaction(fn ->
      {current, owners} = SharedOwnership.current!(category, neighbors)
      SharedOwnership.lock_branches!(owners)

      with :ok <- SharedOwnership.authorize(Identity.fresh_staff(staff), permission, owners),
           {:ok, result} <- change.(current, owners) do
        Delivest.Net.Catalogs.bump_versions(owners)
        {result, owners}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {result, owners}} ->
        Enum.each(owners, &invalidate_menu_cache/1)
        {:ok, result}

      error ->
        error
    end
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

  defp calculate_new_order(nil, nil) do
    1.0
  end

  defp invalidate_menu_cache(branch_id) when not is_nil(branch_id) do
    Delivest.Net.Catalogs.invalidate_menu_cache(branch_id)
  end

  defp invalidate_menu_cache(_), do: :ok

  defp maybe_preload_category(category, opts) do
    case Keyword.get(opts, :preload) do
      nil -> category
      preloads -> Repo.preload(category, preloads)
    end
  end

  defp maybe_preload_query(query, opts) do
    case Keyword.get(opts, :preload) do
      nil -> query
      preloads -> preload(query, ^preloads)
    end
  end

  defp calculate_next_order(branch_id) when not is_nil(branch_id) do
    max_order =
      Category
      |> where([c], c.id in subquery(Relations.branch_membership_query("Category", branch_id)))
      |> select([c], max(c.order))
      |> Repo.one()

    case max_order do
      nil -> 1.0
      val -> val + 1.0
    end
  end

  defp calculate_next_order(_), do: 1.0
end
