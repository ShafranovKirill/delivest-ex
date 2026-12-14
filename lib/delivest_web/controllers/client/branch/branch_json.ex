defmodule DelivestWeb.Client.Branch.BranchJSON do
  alias Delivest.Storefront.BranchProjection

  def index(assigns), do: %{data: BranchProjection.index(assigns)}
  def show(assigns), do: %{data: BranchProjection.show(assigns)}
end
