defmodule Delivest.Popular.Read do
  @moduledoc "Branch settings and ordered manual selections shared by Popular and Net."

  import Ecto.Query

  alias Delivest.Popular.{Entry, Settings}
  alias Delivest.{Relations, Repo}

  def get_settings(branch_id),
    do: Repo.get_by(Settings, branch_id: branch_id) || %Settings{branch_id: branch_id}

  def manual_scope(branch_id) do
    from s in Settings,
      where: s.branch_id == ^branch_id and s.mode == :manual,
      select: %{branch_id: s.branch_id}
  end

  def list_product_ids(branch_id) do
    branch_id
    |> ordered_entries()
    |> select([e], e.product_id)
    |> Repo.all()
  end

  def list_product_ids(branch_id, ids) do
    branch_id
    |> ordered_entries()
    |> where([e], e.product_id in ^ids)
    |> select([e], e.product_id)
    |> Repo.all()
  end

  def list_entries(branch_id) do
    branch_id
    |> ordered_entries()
    |> Repo.all()
    |> entries()
  end

  def entries(rows) do
    Enum.map(rows, fn row ->
      row
      |> Map.update!(:inserted_at, &DateTime.from_naive!(&1, "Etc/UTC"))
      |> Map.update!(:updated_at, &DateTime.from_naive!(&1, "Etc/UTC"))
      |> then(&struct(Entry, &1))
    end)
  end

  defp ordered_entries(branch_id) do
    from(e in subquery(Relations.link_query(:popular_products)),
      where: e.branch_id == ^branch_id,
      order_by: [asc: e.position, asc: e.inserted_at, asc: e.id]
    )
  end
end

defmodule Delivest.Popular do
  @moduledoc """
  Popular products of a branch, shown to customers in the app.

  Two modes: `:auto` computes the top products by sales for the current period,
  `:manual` uses the hand-picked list. The picked list stays in the database
  even while another mode is active, so switching back does not lose it.
  """

  alias Delivest.{Analytics, Audit, Identity, Net, Repo}
  alias Delivest.Net.Catalogs
  alias Delivest.Popular.{Read, Settings}
  alias Delivest.Relations

  @auto_period_days 30

  defdelegate get_settings(branch_id), to: Read
  defdelegate list_entries(branch_id), to: Read
  defdelegate list_product_ids(branch_id), to: Read

  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  def update_settings(staff, branch_id, attrs) do
    edit(staff, branch_id, fn branch_id ->
      old = get_settings(branch_id)

      case old |> Settings.changeset(attrs) |> Repo.insert_or_update() do
        {:ok, settings} ->
          settings =
            if refresh_on_update?(old, settings), do: refresh_snapshot!(settings), else: settings

          if old != settings, do: Catalogs.clear_menu_cache(branch_id)
          settings

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
    |> track(staff, "popular.settings_updated")
  end

  def recalculate(staff, branch_id) do
    edit(staff, branch_id, &recalculate_locked(&1, true))
    |> track(staff, "popular.recalculated")
  end

  def recalculate_branch(branch_id, force? \\ true) do
    Repo.transaction(fn ->
      branch_id = lock_branch!(branch_id)
      recalculate_locked(branch_id, force?)
    end)
  end

  defp recalculate_locked(branch_id, force?) do
    settings = get_settings(branch_id)

    if settings.mode == :auto and
         (force? or Delivest.Popular.RefreshWorker.due?(settings, DateTime.utc_now())) do
      refreshed = refresh_snapshot!(settings)
      if refreshed != settings, do: Catalogs.clear_menu_cache(branch_id)
      refreshed
    else
      settings
    end
  end

  defp lock_branch!(branch_id), do: Relations.popular_lock!(Repo, branch_uuid!(branch_id))

  defp branch_uuid!(branch_id) do
    case Ecto.UUID.cast(branch_id) do
      {:ok, id} -> id
      :error -> Repo.rollback(:forbidden)
    end
  end

  defp edit(staff, branch_id, fun) do
    Repo.transaction(fn ->
      branch_id = lock_branch!(branch_id)

      authorize!(staff, branch_id)
      result = fun.(branch_id)
      # Permissions may have changed while waiting for ownership locks.
      authorize!(staff, branch_id)
      result
    end)
  end

  defp authorize!(staff, branch_id) do
    case Identity.authorize(Identity.fresh_staff(staff), "products.update", branch_id) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp track({:ok, subject} = result, staff, action) do
    with {:ok, event} <- Audit.record(staff, action, subject, publish: false) do
      Repo.after_commit(
        {__MODULE__, :audit, event.id},
        event,
        fn _, latest -> latest end,
        &Audit.publish/1
      )
    end

    result
  end

  defp track(error, staff, action), do: Audit.track(error, staff, action)

  defp refresh_on_update?(old, settings) do
    settings.mode == :auto and (settings.show_in_menu or settings.show_in_cart) and
      (old.mode != :auto or old.auto_limit != settings.auto_limit or
         (not old.show_in_menu and settings.show_in_menu) or
         (not old.show_in_cart and settings.show_in_cart))
  end

  defp refresh_snapshot!(settings) do
    today = Delivest.LocalTime.today(Delivest.LocalTime.timezone(settings.branch_id))
    from_date = Date.add(today, -(@auto_period_days - 1))

    ids =
      settings.branch_id
      |> Analytics.top_products({from_date, today},
        limit: settings.auto_limit,
        sort_by: :quantity
      )
      |> Enum.map(& &1.product_id)

    settings
    |> Ecto.Changeset.change(auto_product_ids: ids, calculated_at: DateTime.utc_now(:second))
    |> Repo.update!()
  end

  @doc "Products of the branch shown as popular, in display order."
  def list_products(branch_id) do
    ids =
      case get_settings(branch_id) do
        %{mode: :off} -> []
        %{mode: :auto, auto_product_ids: ids} -> ids
        %{mode: :manual} -> list_product_ids(branch_id)
      end

    products = Net.list_branch_products_by_ids(branch_id, ids)
    for id <- ids, product = Map.get(products, id), do: product
  end

  def add_product(staff, branch_id, product_id, expected \\ :any) do
    edit(staff, branch_id, fn branch_id ->
      unless valid_id?(product_id), do: Repo.rollback(:product_not_found)
      current = check_selection!(branch_id, expected) || list_product_ids(branch_id)

      Relations.popular_add!(Repo, product_id, branch_id, length(current))
      |> invalidate_changes(branch_id)

      Enum.find(list_entries(branch_id), &(&1.product_id == product_id))
    end)
    |> track(staff, "popular.product_added")
  end

  def replace_products(staff, branch_id, ids, expected \\ :any) do
    edit(staff, branch_id, fn branch_id ->
      unless is_list(ids) and Enum.all?(ids, &valid_id?/1) and
               length(ids) == MapSet.size(MapSet.new(ids)),
             do: Repo.rollback(:invalid_products)

      settings = get_settings(branch_id)
      if expected != :any, do: check_manual_selection!(settings, expected)

      Relations.popular_replace!(Repo, branch_id, ids)
      |> invalidate_changes(branch_id)

      settings
    end)
    |> track(staff, "popular.products_replaced")
  end

  def remove_product(staff, branch_id, product_id, expected \\ :any) do
    edit(staff, branch_id, fn branch_id ->
      unless valid_id?(product_id), do: Repo.rollback(:product_not_found)
      check_selection!(branch_id, expected)

      Relations.popular_remove!(Repo, product_id, branch_id)
      |> invalidate_changes(branch_id)

      :removed
    end)
    |> track(staff, "popular.product_removed")
  end

  def reorder(staff, branch_id, ids, expected \\ :any) do
    Repo.transaction(fn ->
      branch_id = branch_uuid!(branch_id)

      check! = fn id ->
        authorize_reorder!(staff, id)
        {Read.manual_scope(id), :invalid_mode}
      end

      {count, rows} = Relations.popular_reorder_entries!(Repo, branch_id, ids, expected, check!)
      invalidate_changes({count, nil}, branch_id)
      entries = Read.entries(rows)
      authorize_reorder!(staff, branch_id)
      entries
    end)
  end

  defp authorize_reorder!(staff, branch_id) do
    case Identity.authorize_fresh(staff, "products.update", branch_id) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp valid_id?(id),
    do: is_binary(id) and byte_size(id) == 36 and Ecto.UUID.cast(id) == {:ok, id}

  defp check_selection!(_branch_id, :any), do: nil

  defp check_selection!(branch_id, expected),
    do: check_manual_selection!(get_settings(branch_id), expected)

  defp check_manual_selection!(settings, expected) do
    if settings.mode != :manual, do: Repo.rollback(:invalid_mode)
    current = list_product_ids(settings.branch_id)
    if expected != :any and expected != current, do: Repo.rollback(:invalid_order)
    current
  end

  defp invalidate_changes({count, nil}, branch_id) do
    if count > 0, do: Catalogs.clear_menu_cache(branch_id)
  end
end
