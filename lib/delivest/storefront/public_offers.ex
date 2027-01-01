defmodule Delivest.Storefront.PublicOffers do
  @moduledoc "Composed public menus and offer cards for a branch."

  alias Delivest.Net
  alias Delivest.Popular.Read.Selection, as: PopularRead
  alias Delivest.Storefront.Menu

  def menu(branch_id) do
    with {:ok, _} <- Net.active_offer_branch(branch_id),
         {:ok, categories} <- Menu.get_menu_for_branch(branch_id) do
      {:ok, Net.decorate_public_offers(categories, branch_id)}
    end
  end

  def menu_fresh(branch_id) do
    with {:ok, uuid} <- Net.active_public_offer_branch_fresh(branch_id),
         {:ok, categories} <- Menu.get_menu_uncached_for_branch(uuid) do
      {:ok,
       Net.decorate_public_offers(
         categories,
         uuid,
         true,
         Net.public_offer_stop_snapshot(uuid)
       )}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Build a fresh menu for a branch already checked against the storefront revision."
  def menu_fresh_known_active(branch_id, stops) do
    with {:ok, uuid} <- Ecto.UUID.cast(branch_id),
         {:ok, categories} <- Menu.get_menu_uncached_for_branch(uuid) do
      {:ok, Net.decorate_public_offers(categories, uuid, true, stops)}
    end
  end

  def product(branch_id, key) do
    with {:ok, category} <- Net.base_public_offer_product(branch_id, key) do
      case Net.decorate_public_offers(mark_popular([category], branch_id), branch_id) do
        [%{products: [offer]}] -> {:ok, offer}
        _ -> {:error, :not_found}
      end
    end
  end

  def category_preview(branch_id, category_id) do
    category = Net.base_public_offer_category_preview(branch_id, category_id)

    [%{products: offers}] =
      Net.decorate_public_offers(mark_popular([category], branch_id), branch_id)

    offers
  end

  def batches(branch_id) do
    Net.base_public_offer_batches(branch_id)
    |> Stream.map(fn categories ->
      Net.decorate_public_offers(mark_popular(categories, branch_id), branch_id)
    end)
  end

  defp mark_popular(categories, branch_id) do
    ids = categories |> Enum.flat_map(& &1.products) |> Enum.map(& &1.id)
    popular = popular_ids(branch_id, ids)

    Enum.map(categories, fn category ->
      Map.update!(category, :products, fn products ->
        Enum.map(products, &Map.put(&1, :popular, MapSet.member?(popular, &1.id)))
      end)
    end)
  end

  defp popular_ids(branch_id, ids) do
    case PopularRead.get_settings(branch_id) do
      %{show_in_cart: true, mode: :auto, auto_product_ids: auto} ->
        MapSet.new(auto || [])

      %{show_in_cart: true, mode: :manual} ->
        PopularRead.list_product_ids(branch_id, ids)
        |> MapSet.new()

      _ ->
        MapSet.new()
    end
  end

  defdelegate stop_snapshot(branch_id), to: Net, as: :public_offer_stop_snapshot
end
