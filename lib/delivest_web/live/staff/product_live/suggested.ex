defmodule DelivestWeb.Staff.ProductLive.Suggested do
  use DelivestWeb, :live_view

  alias Phoenix.LiveView.JS

  alias Delivest.{Identity, Net}
  alias DelivestWeb.Staff.ProductLive.BranchProducts

  import DelivestWeb.Staff.FoundationComponents, only: [filter_bar: 1]

  on_mount {DelivestWeb.Hooks.Permission, "products.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id
    if connected?(socket), do: Net.Products.subscribe_branch(branch_id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Recommended"),
       branch_id: branch_id,
       search: "",
       picker_open: false,
       can_edit: Identity.can?(socket.assigns.current_staff, "products.update")
     )
     |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    search = Map.get(params, "search", "")
    {:noreply, socket |> assign(search: if(is_binary(search), do: search, else: "")) |> filter()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    query =
      case params["search"] do
        search when is_binary(search) and search != "" -> %{search: search}
        _ -> %{}
      end

    {:noreply,
     push_patch(socket,
       to: ~p"/staff/b/#{socket.assigns.current_branch}/products/suggested?#{query}"
     )}
  end

  def handle_event("open_picker", _, socket) do
    allowed =
      Identity.authorize(
        Identity.fresh_staff(socket.assigns.current_staff),
        "products.update",
        socket.assigns.branch_id
      ) == :ok

    {:noreply, assign(socket, picker_open: allowed, can_edit: allowed)}
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    with {:ok, product} <- Net.get_branch_product(socket.assigns.branch_id, id),
         {:ok, _product} <-
           Net.update_product(Identity.fresh_staff(socket.assigns.current_staff), product, %{
             "suggested" => not product.suggested
           }) do
      {:noreply, load(socket)}
    else
      {:error, :forbidden} -> {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
      _error -> {:noreply, put_flash(socket, :error, gettext("Failed to save"))}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    with {:ok, product} <- Net.get_branch_product(socket.assigns.branch_id, id),
         {:ok, _} <-
           Net.update_product(Identity.fresh_staff(socket.assigns.current_staff), product, %{
             "suggested" => false
           }) do
      {:noreply, load(socket)}
    else
      {:error, :forbidden} -> {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
      _ -> {:noreply, put_flash(socket, :error, gettext("Failed to save"))}
    end
  end

  @impl true
  def handle_info({:product_picker_cancelled, "suggested-picker"}, socket),
    do: {:noreply, assign(socket, picker_open: false)}

  def handle_info({:product_picker_confirmed, "suggested-picker", ids}, socket) do
    branch_id = socket.assigns.branch_id
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    products = BranchProducts.load(branch_id)
    valid = MapSet.new(Enum.map(products, & &1.id))

    result =
      with :ok <- Identity.authorize(staff, "products.update", branch_id),
           true <- MapSet.subset?(MapSet.new(ids), valid) do
        Delivest.Repo.transaction(fn ->
          Enum.each(products, fn product ->
            desired = product.id in ids

            if product.suggested != desired do
              case Net.update_product(staff, product, %{"suggested" => desired}) do
                {:ok, _} -> :ok
                error -> Delivest.Repo.rollback(error)
              end
            end
          end)
        end)
      else
        false -> {:error, :invalid_products}
        error -> error
      end

    case result do
      {:ok, _} -> {:noreply, socket |> assign(picker_open: false) |> load()}
      _ -> {:noreply, put_flash(socket, :error, gettext("Failed to save"))}
    end
  end

  def handle_info({event, _product}, socket) when is_atom(event), do: {:noreply, load(socket)}
  def handle_info(:catalog_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket),
    do: socket |> assign(products: BranchProducts.load(socket.assigns.branch_id)) |> filter()

  defp filter(socket) do
    %{products: products, search: search} = socket.assigns
    assign(socket, shown: BranchProducts.filter(products, search, & &1.suggested))
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar
      id="suggested-toolbar"
      title={gettext("Recommended")}
      show_title
      back={~p"/staff/b/#{@current_branch}/products/collections"}
    >
      <:filters>
        <.filter_bar
          id="suggested-filter"
          query={@search}
          query_name="search"
          query_placeholder={gettext("Search products...")}
          reset_path={~p"/staff/b/#{@current_branch}/products/suggested"}
          compact
        />
      </:filters>
      <:primary_action>
        <button
          :if={@can_edit}
          id="suggested-add-products"
          type="button"
          class="staff-button staff-button-primary staff-button-sm"
          phx-click={JS.push_focus() |> JS.push("open_picker")}
        >{gettext("Add products")}</button>
      </:primary_action>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.table
        id="suggested-list"
        rows={@shown}
        row_id={&"suggested-list-#{&1.id}"}
        empty_title={if(@search == "", do: gettext("No products"), else: gettext("Nothing found"))}
      >
        <:col :let={product} label={gettext("Product")}>
          <.link navigate={~p"/staff/b/#{@current_branch}/products/#{product.id}"}>{product.name}</.link>
        </:col>
        <:col :let={product} label={gettext("Recommended")}>
          <span :if={product.suggested} class="staff-badge staff-badge-ghost">{gettext("Recommended")}</span>
        </:col>
        <:action :let={product} :if={@can_edit}>
          <button
            type="button"
            class="staff-button staff-button-ghost"
            phx-click="remove"
            phx-value-id={product.id}
            aria-label={gettext("Remove")}
          >{gettext("Remove")}</button>
        </:action>
      </.table>
      <.live_component
        :if={@picker_open}
        module={DelivestWeb.Staff.ProductLive.ProductPicker}
        id="suggested-picker"
        products={@products}
        selected_ids={for p <- @products, p.suggested, do: p.id}
        title={gettext("Add products")}
        on_save={fn ids -> send(self(), {:product_picker_confirmed, "suggested-picker", ids}) end}
        on_cancel={fn -> send(self(), {:product_picker_cancelled, "suggested-picker"}) end}
      />
    </div>
    """
  end
end
