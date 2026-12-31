defmodule DelivestWeb.Staff.ProductLive.Suggested do
  use DelivestWeb, :live_view

  alias Phoenix.LiveView.JS

  alias Delivest.{Identity, Net}
  alias Delivest.Net.Suggestions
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

    {:noreply,
     assign(socket,
       picker_open: allowed,
       can_edit: allowed,
       picker_selection: Suggestions.selected_ids(socket.assigns.products)
     )}
  end

  def handle_event("toggle", %{"id" => id}, socket), do: change(socket, id, :toggle)
  def handle_event("remove", %{"id" => id}, socket), do: change(socket, id, :remove)

  @impl true
  def handle_info({:product_picker_cancelled, "suggested-picker"}, socket),
    do: {:noreply, assign(socket, picker_open: false)}

  def handle_info({:product_picker_confirmed, "suggested-picker", ids}, socket) do
    %{current_staff: staff, branch_id: branch_id, picker_selection: original_ids} = socket.assigns

    case Suggestions.replace(staff, branch_id, original_ids, ids) do
      {:ok, _} -> {:noreply, socket |> assign(picker_open: false) |> load()}
      error -> {:noreply, put_save_error(socket, error)}
    end
  end

  def handle_info({event, _product}, socket) when is_atom(event), do: {:noreply, load(socket)}
  def handle_info(:catalog_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp change(socket, id, action) do
    case Suggestions.change(socket.assigns.current_staff, socket.assigns.branch_id, id, action) do
      {:ok, _} -> {:noreply, load(socket)}
      error -> {:noreply, put_save_error(socket, error)}
    end
  end

  defp put_save_error(socket, {:error, :forbidden}),
    do: put_flash(socket, :error, gettext("Permission denied"))

  defp put_save_error(socket, {:error, :conflict}),
    do:
      put_flash(
        socket,
        :error,
        gettext("The product selection changed. Close and reopen the picker.")
      )

  defp put_save_error(socket, _error), do: put_flash(socket, :error, gettext("Failed to save"))

  defp load(socket),
    do: socket |> assign(products: BranchProducts.load(socket.assigns.branch_id)) |> filter()

  defp filter(socket) do
    %{products: products, search: search} = socket.assigns
    assign(socket, shown: BranchProducts.filter(products, search, & &1.suggested))
  end

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/products/collections"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="suggested-toolbar" more_icon_only>
      <:more_actions>
        <.table_columns_menu
          id="suggested-list"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "column-0", label: gettext("Product")},
            %{key: "column-1", label: gettext("Recommended")}
          ]}
        />
      </:more_actions>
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
        <.button
          :if={@can_edit}
          variant="primary"
          id="suggested-add-products"
          type="button"
          class="staff-button-sm"
          phx-click={JS.push_focus() |> JS.push("open_picker")}
        >{gettext("Add products")}</.button>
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
        show_column_chooser={false}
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
          <.button
            variant="outline"
            type="button"
            phx-click="remove"
            phx-value-id={product.id}
            aria-label={gettext("Remove")}
          >{gettext("Remove")}</.button>
        </:action>
      </.table>
      <.live_component
        :if={@picker_open}
        module={DelivestWeb.Staff.ProductLive.ProductPicker}
        id="suggested-picker"
        products={@products}
        selected_ids={@picker_selection}
        title={gettext("Add products")}
        on_save={fn ids -> send(self(), {:product_picker_confirmed, "suggested-picker", ids}) end}
        on_cancel={fn -> send(self(), {:product_picker_cancelled, "suggested-picker"}) end}
      />
    </div>
    """
  end
end
