defmodule DelivestWeb.Client.Stock.StockJSON do
  alias Delivest.Storefront.StoriesProjection

  def index(%{stocks: stocks}), do: %{data: StoriesProjection.list(stocks)}
end
