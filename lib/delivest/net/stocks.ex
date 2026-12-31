defmodule Delivest.Net.Stocks do
  import Ecto.Query
  alias Delivest.Net.{Catalogs, Neighbors, Product, SharedOwnership, Stock, StockProducts}
  alias Delivest.{Features, Identity, Repo, Relations}

  def list_staff_stocks_for_branch(staff, branch_id) when not is_nil(branch_id) do
    with {:ok, id} <- Relations.uuid(branch_id),
         :ok <- Identity.authorize(Identity.fresh_staff(staff), "stocks.read", id) do
      from(s in Stock,
        join: owners in subquery(Relations.owners_query("Stock")),
        on: owners.id == s.id,
        where: type(^id, :binary_id) in owners.owner_ids,
        order_by: [asc: s.order, asc: s.id],
        select_merge: %{owner_snapshot: owners.owner_ids},
        preload: [:media]
      )
      |> Repo.all()
      |> StockProducts.preload(id, :staff)
    else
      _ -> {:error, :forbidden}
    end
  end

  def list_staff_stocks_for_branch(_staff, _branch_id), do: []

  def stock_product_options(branch_id) do
    from(p in StockProducts.query(branch_id), order_by: [p.name, p.id], preload: [:category])
    |> Repo.all()
  end

  def list_stocks_for_branch(branch_id) when not is_nil(branch_id) do
    if Features.enabled?("stocks", {:branch, branch_id}),
      do: list_enabled_stocks(branch_id),
      else: []
  end

  def list_stocks_for_branch(_), do: []

  defp list_enabled_stocks(branch_id) do
    case Cachex.fetch(:stock_cache, branch_id, fn _key ->
           stocks = fetch_stocks_for_branch(branch_id)
           {:commit, stocks, expire: :timer.hours(1)}
         end) do
      {:ok, stocks} -> StockProducts.preload(stocks, branch_id)
      {:commit, stocks} -> StockProducts.preload(stocks, branch_id)
      _ -> fetch_stocks_for_branch(branch_id) |> StockProducts.preload(branch_id)
    end
  end

  def list_stocks_uncached_for_branch(branch_id) when not is_nil(branch_id),
    do:
      if(Features.enabled?("stocks", {:branch, branch_id}),
        do: fetch_stocks_for_branch(branch_id) |> StockProducts.preload(branch_id),
        else: []
      )

  def list_stocks_uncached_for_branch(_), do: []

  def create_stock(staff, branch_id, attrs) do
    Catalogs.audit_transaction(
      fn -> do_create_stock(staff, branch_id, attrs) end,
      staff,
      "stock.created",
      branch_id: branch_id
    )
  end

  defp do_create_stock(staff, branch_id, attrs) do
    write(fn ->
      changeset = changeset(%Stock{}, attrs)
      lock_product(changeset)
      SharedOwnership.lock_branches!([branch_id])

      with :ok <- Identity.authorize(Identity.fresh_staff(staff), "stocks.create", branch_id),
           :ok <- validate_product(changeset, [branch_id]),
           ordered = Ecto.Changeset.put_change(changeset, :order, calculate_next_order(branch_id)),
           {:ok, stock} <- Repo.insert(ordered),
           {:ok, _} <-
             Relations.command(Relations.Context.creator(Repo, staff, branch_id, stock.id), %{
               key: :branch_stocks,
               from: branch_id,
               to: stock.id,
               action: {:attach, :preserve}
             }) do
        {:ok, {stock, [branch_id]}}
      end
    end)
  end

  def update_stock(staff, %Stock{} = stock, attrs) do
    Catalogs.audit_transaction(
      fn ->
        mutate(staff, stock, "stocks.update", [], attrs, fn current, owners ->
          changeset = changeset(current, attrs)
          with :ok <- validate_product(changeset, owners), do: Repo.update(changeset)
        end)
      end,
      staff,
      "stock.updated"
    )
  end

  def update_stock_order(staff, %Stock{} = stock, branch_id, {above, below}) do
    mutate(staff, stock, "stocks.update", [above, below], nil, fn current, owners ->
      with true <- branch_id in owners,
           rows =
             Repo.all(
               from s in Stock,
                 where: s.id in subquery(Relations.branch_targets_query("Stock", [branch_id])),
                 order_by: [s.order, s.id],
                 select: %{id: s.id, order: s.order}
             ),
           {:ok, top, bottom} <- Neighbors.orders(rows, current.id, above, below) do
        current
        |> Ecto.Changeset.change(order: calculate_new_order(top, bottom))
        |> Repo.update()
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  def update_stock_order(_, _, _, _), do: {:error, :forbidden}

  def delete_stock(staff, %Stock{} = stock) do
    Catalogs.audit_transaction(
      fn ->
        mutate(staff, stock, "stocks.delete", [], nil, fn current, _owners ->
          Repo.delete(current)
        end)
      end,
      staff,
      "stock.deleted"
    )
  end

  defp mutate(staff, stock, permission, neighbors, attrs, operation) do
    write(fn ->
      {current, owners} = SharedOwnership.current!(stock, neighbors)
      if attrs, do: lock_product(changeset(current, attrs))
      SharedOwnership.lock_branches!(owners)

      with :ok <- SharedOwnership.authorize(Identity.fresh_staff(staff), permission, owners),
           {:ok, result} <- operation.(%{current | owner_snapshot: owners}, owners) do
        {:ok, {result, owners}}
      end
    end)
  end

  defp changeset(stock, attrs), do: Stock.changeset(stock, Map.drop(attrs, [:order, "order"]))

  defp lock_product(changeset) do
    if id = Ecto.Changeset.get_change(changeset, :product_id) do
      Repo.one(from p in Product, where: p.id == ^id, select: p.id, lock: "FOR UPDATE")
    end
  end

  defp validate_product(changeset, owners) do
    id = Ecto.Changeset.get_change(changeset, :product_id)

    if StockProducts.available?(Repo, id, owners) do
      :ok
    else
      {:error,
       changeset
       |> Ecto.Changeset.add_error(:product_id, "is unavailable")
       |> Map.put(:action, :validate)}
    end
  end

  defp write(fun) do
    case Repo.transact(fun) do
      {:ok, {stock, owners}} ->
        Repo.after_commit(:stock_cache, MapSet.new(owners), &MapSet.union/2, fn ids ->
          Enum.each(ids, &Cachex.del(:stock_cache, &1))
        end)

        {:ok, %{stock | owner_snapshot: owners}}

      error ->
        error
    end
  end

  defp fetch_stocks_for_branch(branch_id) do
    Stock
    |> where(
      [s],
      s.id in subquery(Relations.branch_targets_query("Stock", [branch_id])) and
        s.is_active == true
    )
    |> order_by([s], asc: s.order, asc: s.id)
    |> preload([:media])
    |> Repo.all()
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

  defp calculate_next_order(branch_id) when not is_nil(branch_id) do
    max_order =
      Stock
      |> where([s], s.id in subquery(Relations.branch_targets_query("Stock", [branch_id])))
      |> select([s], max(s.order))
      |> Repo.one()

    case max_order do
      nil -> 1.0
      val -> val + 1.0
    end
  end

  defp calculate_next_order(_), do: 1.0
end
