defmodule Delivest.Pagination do
  @moduledoc "Shared page size normalization for branch registers and staff lists."

  @sizes [20, 50, 100]

  def sizes, do: @sizes

  def size(value) when value in [10, 25, "10", "25"], do: 20
  def size(value) when value in @sizes, do: value
  def size(value) when value in ["20", "50", "100"], do: String.to_integer(value)
  def size(_), do: 20
end
