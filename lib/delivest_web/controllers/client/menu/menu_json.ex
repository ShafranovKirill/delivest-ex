defmodule DelivestWeb.Client.Menu.MenuJSON do
  alias Delivest.Storefront.MenuProjection

  def index(assigns), do: %{data: MenuProjection.index(assigns)}
end
