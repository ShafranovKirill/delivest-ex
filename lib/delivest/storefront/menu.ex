defmodule Delivest.Storefront.Menu do
  @moduledoc "Versioned branch menu shared by storefront and staff order entry."
  alias Delivest.Net
  alias Delivest.Popular.Read.Selection, as: PopularRead

  @popular_category_id "00000000-0000-4000-8000-000000000001"

  @ttl :timer.hours(1)

  def get_menu_for_branch(branch_id) do
    case Ecto.UUID.cast(branch_id) do
      {:ok, uuid} ->
        if Delivest.Repo.in_transaction?(), do: {:ok, build(uuid)}, else: fetch(uuid)

      :error ->
        {:error, :invalid_branch_id}
    end
  end

  def get_menu_uncached_for_branch(branch_id) do
    case Ecto.UUID.cast(branch_id) do
      {:ok, uuid} -> {:ok, build(uuid)}
      :error -> {:error, :invalid_branch_id}
    end
  end

  defp fetch(branch_id) do
    version = Net.catalog_version(branch_id)
    key = {:branch_catalog, branch_id, version}

    case safe_cache(fn ->
           Cachex.fetch(:menu_cache, key, fn _ -> {:commit, build(branch_id), expire: @ttl} end)
         end) do
      {:ok, menu} -> {:ok, menu}
      {:commit, menu} -> {:ok, menu}
      _ -> {:ok, build(branch_id)}
    end
  end

  defp safe_cache(fun) do
    fun.()
  catch
    :exit, _reason -> {:error, :cache_unavailable}
  end

  defp build(branch_id) do
    menu = Net.base_menu(branch_id)
    settings = PopularRead.get_settings(branch_id)
    ids = if settings.mode == :off, do: [], else: popular_ids(settings, branch_id)
    selected = MapSet.new(ids)

    menu =
      Enum.map(menu, fn category ->
        Map.update!(category, :products, fn products ->
          Enum.map(
            products,
            &Map.put(&1, :popular, settings.show_in_cart and MapSet.member?(selected, &1.id))
          )
        end)
      end)

    if settings.show_in_menu and ids != [] do
      by_id = menu |> Enum.flat_map(& &1.products) |> Map.new(&{&1.id, &1})
      products = ids |> Enum.map(&Map.get(by_id, &1)) |> Enum.reject(&is_nil/1)

      if products == [] do
        menu
      else
        [
          %{
            id: @popular_category_id,
            name: "Popular",
            order: -1.0,
            is_active: true,
            products: products
          }
          | menu
        ]
      end
    else
      menu
    end
  end

  defp popular_ids(%{mode: :manual}, branch_id), do: PopularRead.list_product_ids(branch_id)
  defp popular_ids(%{mode: :auto, auto_product_ids: ids}, _branch_id), do: ids
end
