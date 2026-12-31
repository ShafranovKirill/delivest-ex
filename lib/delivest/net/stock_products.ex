defmodule Delivest.Net.StockProducts do
  @moduledoc false
  alias Delivest.Net.{Products, PublicOffers}

  def query(branch_id), do: PublicOffers.product_query(branch_id)

  # The writer holds the product and owner locks. Check all owners in one query,
  # including CRM settings for combos, without consulting the branch cache.
  def available?(_repo, nil, _branch_ids), do: true
  def available?(_repo, _product_id, []), do: false

  def available?(repo, product_id, branch_ids),
    do: PublicOffers.available_in_all?(repo, product_id, branch_ids)

  def preload(stocks, branch_id, audience \\ :public) do
    ids = stocks |> Enum.map(& &1.product_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    products = load_products(ids, branch_id, audience)

    Enum.map(stocks, fn stock ->
      product = Map.get(products, stock.product_id)
      # Staff commands compare the stored FK to guard a stale form. Public
      # callers must not receive the foreign identifier or the association.
      id = if audience == :staff or not is_nil(product), do: stock.product_id
      %{stock | product: product, product_id: id}
    end)
  end

  defp load_products([], _branch_id, _audience), do: %{}

  defp load_products(ids, branch_id, :public) do
    branch_id
    |> PublicOffers.active_products(ids)
    |> Map.new(&{&1.id, &1})
  end

  defp load_products(ids, branch_id, :staff) do
    # Editors need inactive items to display the existing warning.
    branch_id
    |> Products.list_branch_cart_products_by_ids(ids)
    |> Map.reject(fn {_id, product} -> not is_nil(product.deleted_at) end)
  end
end
