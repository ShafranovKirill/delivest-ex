defmodule DelivestWeb.Staff.PaginationPolicy do
  @moduledoc "Shared staff page sizes and visibility rules for server-backed lists."

  defdelegate sizes(), to: Delivest.Pagination

  defdelegate size(value), to: Delivest.Pagination

  def page(value, total, page_size) do
    requested = positive(value)

    if is_integer(total) and total >= 0 do
      min(requested, max(1, div(total + max(1, page_size) - 1, max(1, page_size))))
    else
      requested
    end
  end

  def show?(total, page_size, current_page, has_next \\ false) do
    cond do
      is_nil(total) -> true
      has_next -> true
      current_page != 1 -> true
      not is_integer(page_size) or page_size < total -> true
      total <= 20 -> false
      true -> true
    end
  end

  @doc "Rewrites pagination keys on the current route without changing other encoded query keys."
  def canonical_url(url, page, size) do
    uri = URI.parse(url)

    query =
      (uri.query || "")
      |> String.split("&", trim: true)
      |> Enum.reject(&String.match?(&1, ~r/^(?:page|page_size)=/))
      |> Kernel.++(["page=#{page}", "page_size=#{size}"])
      |> Enum.join("&")

    uri.path <> "?" <> query
  end

  defp positive(value) when is_integer(value) and value > 0, do: value

  defp positive(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> number
      _ -> 1
    end
  end

  defp positive(_), do: 1
end
