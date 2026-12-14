defmodule DelivestWeb.Client.Franchise.FranchiseJSON do
  alias Delivest.Storefront.FranchiseProjection

  def show(assigns), do: %{data: FranchiseProjection.show(assigns)}
  def document(assigns), do: %{data: FranchiseProjection.document(assigns)}
end
