defmodule Delivest.Net.RelationPolicy do
  @moduledoc "Catalog and staff policy for protected ownership writes."
  @behaviour Delivest.RelationsPolicy

  import Ecto.Query
  alias Delivest.Identity
  alias Delivest.Net.{Product, Stock, StockProducts}

  @impl true
  def stock_product(_repo, %{type: type}, _id) when type != :stock, do: nil

  def stock_product(repo, _pair, id),
    do: repo.one(from s in Stock, where: s.id == ^id, select: s.product_id)

  @impl true
  def lock_stock_product(_repo, nil), do: :ok

  def lock_stock_product(repo, id) do
    case repo.one(from p in Product, where: p.id == ^id, select: p.id, lock: "FOR UPDATE") do
      nil -> {:error, :forbidden}
      _ -> :ok
    end
  end

  @impl true
  def lock_branches(repo, ids, allow_archived),
    do: Identity.ownership_lock_branches(repo, ids, allow_archived)

  @impl true
  def available?(repo, pair, product_id, ids, action, staff),
    do:
      staff == :service or pair.type != :stock or action == :detach or
        StockProducts.available?(repo, product_id, ids)

  @impl true
  def authorize(_repo, staff, _pair, _owners, _branch_id, _creator)
      when staff in [:service, :catalog],
      do: :ok

  def authorize(repo, staff, pair, owners, branch_id, creator),
    do: Identity.ownership_authorize(repo, staff, pair.type, owners, branch_id, creator)
end
