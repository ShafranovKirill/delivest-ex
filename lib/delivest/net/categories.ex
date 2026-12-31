defmodule Delivest.Net.Categories do
  import Ecto.Query

  alias Ecto.Multi
  alias Delivest.{Repo, Identity, Relations}
  alias Delivest.Net.Category
  alias Delivest.Net.SharedOwnership
  alias Delivest.Relations.EntityRelation
  alias Delivest.Identity.Staff
  alias Delivest.Audit

  @spec list_category_for_branch(binary(), keyword()) :: [Category.t()]
  def list_category_for_branch(branch_id, _opts \\ []) do
    category_ids = Relations.list_target_ids("Branch", branch_id, "Category")

    products_query =
      from p in Delivest.Net.Product,
        join: r in EntityRelation,
        on:
          r.to_entity_type == "Product" and r.to_id == p.id and
            r.from_entity_type == "Branch" and r.from_id == ^branch_id,
        where: p.is_active == true and is_nil(p.deleted_at),
        order_by: [asc_nulls_last: p.order, asc: p.name],
        preload: [:media]

    Category
    |> where([c], c.id in ^category_ids)
    |> where([c], c.is_active == true)
    |> order_by([c], asc: c.order)
    |> preload(products: ^products_query)
    |> Repo.all()
  end

  def list_branch_categories(branch_id) do
    category_ids = Relations.list_target_ids("Branch", branch_id, "Category")

    Category
    |> where([c], c.id in ^category_ids)
    |> order_by([c], asc: c.order)
    |> Repo.all()
  end

  @spec list_staff_categories_for_branch(Staff.t(), binary(), keyword()) ::
          [Category.t()] | {:error, :forbidden}
  def list_staff_categories_for_branch(staff, branch_id, opts \\ []) do
    staff = Identity.fresh_staff(staff)

    if Identity.authorize(staff, "categories.read", branch_id) == :ok do
      category_ids = Relations.list_target_ids("Branch", branch_id, "Category")

      Category
      |> where([c], c.id in ^category_ids)
      |> order_by([c], asc: c.order)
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
    staff
    |> do_create_category(branch_id, attrs)
    |> Audit.track(staff, "category.created", branch_id: branch_id)
  end

  defp do_create_category(staff, branch_id, attrs) do
    staff = Identity.fresh_staff(staff)

    if Identity.authorize(staff, "categories.create", branch_id) == :ok do
      next_order = calculate_next_order(branch_id)

      attrs_with_order =
        attrs
        |> Map.put("order", next_order)

      Multi.new()
      |> Multi.insert(:category, Category.changeset(%Category{}, attrs_with_order))
      |> Multi.run(:relation, fn repo, %{category: category} ->
        case Relations.create_relation(repo, "Branch", branch_id, "Category", category.id, %{}) do
          {:ok, relation} -> {:ok, relation}
          {:error, reason} -> {:error, reason}
        end
      end)
      |> Multi.run(:catalog_version, fn _repo, _changes ->
        {:ok, Delivest.Net.Catalogs.bump_versions([branch_id])}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{category: created_category}} ->
          invalidate_menu_cache(branch_id)
          {:ok, created_category}

        {:error, _failed_operation, error, _changes_so_far} ->
          {:error, error}
      end
    else
      {:error, :forbidden}
    end
  end

  def find_or_create_category_by_name(staff, branch_id, name) when is_binary(name) do
    name = String.trim(name)

    if name == "" do
      {:ok, nil}
    else
      category_ids = Relations.list_target_ids("Branch", branch_id, "Category")

      existing =
        Category
        |> where([c], c.id in ^category_ids)
        |> where([c], fragment("lower(?) = lower(?)", c.name, ^name))
        |> Repo.one()

      case existing do
        %Category{} = cat ->
          {:ok, cat}

        nil ->
          create_category(staff, branch_id, %{"name" => name, "is_active" => true})
      end
    end
  end

  def find_or_create_category_by_name(_staff, _branch_id, _), do: {:ok, nil}

  @spec update_category(Staff.t(), Category.t(), map()) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def update_category(staff, %Category{} = updateble_category, attrs) do
    staff
    |> do_update_category(updateble_category, attrs)
    |> Audit.track(staff, "category.updated")
  end

  defp do_update_category(staff, %Category{} = updateble_category, attrs) do
    staff = Identity.fresh_staff(staff)

    if SharedOwnership.authorize(staff, "categories.update", "Category", updateble_category.id) ==
         :ok do
      branch_ids = SharedOwnership.branches("Category", updateble_category.id)

      updateble_category
      |> Category.changeset(attrs)
      |> then(&SharedOwnership.write(branch_ids, fn -> Repo.update(&1) end))
      |> case do
        {:ok, updated_category} ->
          invalidate_category(updated_category.id)
          {:ok, updated_category}

        {:error, changeset} ->
          {:error, changeset}
      end
    else
      {:error, :forbidden}
    end
  end

  @spec delete_category(Staff.t(), Category.t()) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def delete_category(staff, %Category{} = category) do
    staff
    |> do_delete_category(category)
    |> Audit.track(staff, "category.deleted")
  end

  defp do_delete_category(staff, %Category{} = category) do
    staff = Identity.fresh_staff(staff)
    branch_ids = SharedOwnership.branches("Category", category.id)

    if SharedOwnership.authorize(staff, "categories.delete", "Category", category.id) == :ok do
      case SharedOwnership.write(branch_ids, fn -> Repo.delete(category) end) do
        {:ok, deleted_category} ->
          Enum.each(branch_ids, &invalidate_menu_cache/1)
          {:ok, deleted_category}

        {:error, changeset} ->
          {:error, changeset}
      end
    else
      {:error, :forbidden}
    end
  end

  @spec update_category_order(Staff.t(), Category.t(), float() | nil, float() | nil) ::
          {:ok, Category.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def update_category_order(staff, %Category{} = category, above_order, below_order) do
    staff = Identity.fresh_staff(staff)

    if SharedOwnership.authorize(staff, "categories.update", "Category", category.id) == :ok do
      branch_ids = SharedOwnership.branches("Category", category.id)
      new_order = calculate_new_order(above_order, below_order)

      category
      |> Category.changeset(%{"order" => new_order})
      |> then(&SharedOwnership.write(branch_ids, fn -> Repo.update(&1) end))
      |> case do
        {:ok, updated_category} ->
          invalidate_category(updated_category.id)

          {:ok, updated_category}

        {:error, changeset} ->
          {:error, changeset}
      end
    else
      {:error, :forbidden}
    end
  end

  defp invalidate_category(category_id),
    do: Enum.each(SharedOwnership.branches("Category", category_id), &invalidate_menu_cache/1)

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
    category_ids = Relations.list_target_ids("Branch", branch_id, "Category")

    max_order =
      Category
      |> where([c], c.id in ^category_ids)
      |> select([c], max(c.order))
      |> Repo.one()

    case max_order do
      nil -> 1.0
      val -> val + 1.0
    end
  end

  defp calculate_next_order(_), do: 1.0
end
