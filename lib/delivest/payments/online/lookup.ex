defmodule Delivest.Payments.Online.Lookup do
  @moduledoc false

  # A single matching item is conclusive only after the final page.
  def unique(fetch, params, metadata) do
    page(fetch, params, metadata, MapSet.new(), nil)
  end

  defp page(fetch, params, metadata, seen, found) do
    case fetch.(params) do
      {:ok, %{"items" => items} = response} when is_list(items) ->
        with {:ok, match} <- collect(items, metadata, found) do
          case response["next_cursor"] do
            nil ->
              if match, do: {:ok, match}, else: {:error, :not_found}

            cursor when is_binary(cursor) and cursor != "" ->
              if MapSet.member?(seen, cursor) or MapSet.size(seen) >= 49 do
                {:error, :scan_incomplete}
              else
                page(
                  fetch,
                  Keyword.put(params, :cursor, cursor),
                  metadata,
                  MapSet.put(seen, cursor),
                  match
                )
              end

            _ ->
              {:error, :scan_incomplete}
          end
        end

      {:error, _} = error ->
        error

      _ ->
        {:error, :scan_incomplete}
    end
  end

  defp collect([], _metadata, found), do: {:ok, found}

  defp collect([%{"id" => id} = item | rest], metadata, found) when is_binary(id) and id != "" do
    fields = item["metadata"] || %{}

    cond do
      not is_map(fields) ->
        {:error, :scan_incomplete}

      not Enum.all?(metadata, fn {key, value} -> fields[key] == value end) ->
        collect(rest, metadata, found)

      found != nil ->
        {:error, :ambiguous}

      true ->
        collect(rest, metadata, item)
    end
  end

  defp collect(_, _, _), do: {:error, :scan_incomplete}
end
