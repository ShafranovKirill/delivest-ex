defmodule Delivest.MenuCache do
  @moduledoc "Evict versioned menu entries without loading a projection or changing a revision."
  @cache :menu_cache

  def evict(scope) do
    if MapSet.member?(scope, :all) do
      safe_cache(fn -> Cachex.clear(@cache) end)
    else
      evict_branches(scope)
    end

    :ok
  end

  defp evict_branches(scope) do
    safe_cache(fn ->
      with {:ok, keys} <- Cachex.keys(@cache) do
        Enum.each(keys, fn
          {:branch_catalog, branch_id, _} = key ->
            if MapSet.member?(scope, branch_id), do: Cachex.del(@cache, key)

          _ ->
            :ok
        end)
      end
    end)
  end

  defp safe_cache(fun) do
    fun.()
  catch
    :exit, _reason -> {:error, :cache_unavailable}
  end
end
