defmodule DelivestWeb.Staff.ProductLive.StopList do
  use DelivestWeb, :live_view

  alias Phoenix.LiveView.JS

  alias Delivest.{Identity, Net}
  alias Delivest.Net.Stops
  alias DelivestWeb.Staff.ProductLive.BranchProducts

  import DelivestWeb.Staff.ProductLive.StopControl, only: [stop_control: 1]
  import DelivestWeb.Staff.FoundationComponents, only: [filter_bar: 1]

  on_mount {DelivestWeb.Hooks.Permission, "products.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id
    if connected?(socket), do: Net.Products.subscribe_branch(branch_id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Stop list"),
       branch_id: branch_id,
       categories: Net.list_branch_categories(branch_id),
       params: %{},
       search: "",
       category_id: "",
       picker_products: [],
       picker_open: false,
       can_edit: Identity.can?(socket.assigns.current_staff, "stops.update")
     )
     |> stream_configure(:stopped_products, dom_id: &"stop-list-#{&1.id}")
     |> stream(:stopped_products, [])}
  end

  @impl true
  def handle_params(params, url, socket) do
    {:noreply, load_page(socket, params, url)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    search = if is_binary(params["search"]), do: params["search"], else: ""
    category_id = if is_binary(params["category_id"]), do: params["category_id"], else: ""

    {:noreply,
     push_patch(socket,
       to:
         ~p"/staff/b/#{socket.assigns.current_branch}/products/stops?#{%{search: search, category_id: category_id}}"
     )}
  end

  def handle_event("open_picker", _, socket) do
    if socket.assigns.can_edit do
      {:noreply,
       assign(socket,
         picker_open: true,
         picker_selection: Stops.selection(socket.assigns.stops),
         picker_products: BranchProducts.load(socket.assigns.branch_id)
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("update_page_size", %{"page_size" => size}, socket)
      when size in ~w(20 50 100) do
    {:noreply,
     push_patch(socket,
       to: stop_path(socket.assigns, %{"page_size" => size, "page" => 1})
     )}
  end

  def handle_event("update_page_size", _, socket), do: {:noreply, socket}

  def handle_event("stop", %{"id" => id, "period" => period}, socket)
      when period in ~w(today until_resumed) do
    result =
      Stops.stop(
        socket.assigns.current_staff,
        socket.assigns.branch_id,
        id,
        String.to_existing_atom(period)
      )

    handle_result(socket, result)
  end

  def handle_event("resume", %{"id" => id}, socket) do
    result = Stops.resume(socket.assigns.current_staff, socket.assigns.branch_id, id)
    handle_result(socket, result)
  end

  @impl true
  def handle_info({:product_picker_cancelled, "stop-picker"}, socket),
    do: {:noreply, assign(socket, picker_open: false, picker_products: [])}

  def handle_info({:product_picker_confirmed, "stop-picker", ids}, socket) do
    %{current_staff: staff, branch_id: branch_id, picker_selection: original} = socket.assigns

    case Stops.replace_manual(staff, branch_id, original, ids) do
      {:ok, _} -> {:noreply, socket |> assign(picker_open: false, picker_products: []) |> load()}
      error -> handle_result(socket, error)
    end
  end

  def handle_info(:stops_changed, socket), do: {:noreply, load(socket)}
  def handle_info(:catalog_changed, socket), do: {:noreply, load(socket)}
  def handle_info({event, _product}, socket) when is_atom(event), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp handle_result(socket, {:ok, _}), do: {:noreply, load(socket)}

  defp handle_result(socket, {:error, :forbidden}),
    do: {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

  defp handle_result(socket, {:error, :conflict}),
    do:
      {:noreply,
       put_flash(socket, :error, gettext("The stop list changed. Close and reopen the picker."))}

  defp handle_result(socket, _error),
    do: {:noreply, put_flash(socket, :error, gettext("Failed to update the stop list"))}

  defp load(socket) do
    load_page(socket, socket.assigns.params, stop_path(socket.assigns, %{}))
  end

  defp load_page(socket, params, url) do
    search = if is_binary(params["search"]), do: params["search"], else: ""
    category_id = if is_binary(params["category_id"]), do: params["category_id"], else: ""
    raw_page = if is_binary(params["page"]), do: params["page"], else: "1"

    page =
      case Integer.parse(raw_page) do
        {number, ""} when number > 0 -> number
        _ -> 1
      end

    size = DelivestWeb.Staff.PaginationPolicy.size(params["page_size"])
    stops = Stops.by_product(socket.assigns.branch_id)

    filters =
      [{:name, "ilike_and", search}, {:category_id, "==", category_id}]
      |> Enum.reject(fn {_, _, value} -> value == "" end)
      |> Enum.with_index()
      |> Map.new(fn {{field, op, value}, index} ->
        {to_string(index), %{"field" => to_string(field), "op" => op, "value" => value}}
      end)

    query = %{"page" => page, "page_size" => size, "filters" => filters}

    case Net.list_staff_products_for_branch(
           socket.assigns.current_staff,
           socket.assigns.branch_id,
           query,
           preload: [:category],
           only_ids: Map.keys(stops)
         ) do
      {:ok, {products, meta}} ->
        canonical_page = DelivestWeb.Staff.PaginationPolicy.page(page, meta.total_count, size)

        if canonical_page != page or
             (params["page_size"] && to_string(size) != to_string(params["page_size"])) do
          push_patch(socket,
            to: DelivestWeb.Staff.PaginationPolicy.canonical_url(url, canonical_page, size)
          )
        else
          socket
          |> assign(
            params: params,
            search: search,
            category_id: category_id,
            stops: stops,
            meta: meta
          )
          |> stream(:stopped_products, products, reset: true)
        end

      {:error, _} ->
        socket
        |> assign(
          params: %{},
          search: "",
          category_id: "",
          stops: stops,
          meta: %Flop.Meta{
            total_count: 0,
            total_pages: 0,
            current_page: 1,
            page_size: 20,
            flop: %Flop{}
          }
        )
        |> stream(:stopped_products, [], reset: true)
    end
  end

  defp stop_path(assigns, overrides) do
    params =
      %{
        "search" => assigns.search,
        "category_id" => assigns.category_id,
        "page" => assigns.meta.current_page,
        "page_size" => assigns.meta.page_size
      }
      |> Map.merge(overrides)
      |> Enum.reject(fn {_, value} -> value in [nil, ""] end)
      |> Map.new()

    ~p"/staff/b/#{assigns.current_branch}/products/stops?#{params}"
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="stop-list-toolbar" more_icon_only>
      <:more_actions>
        <.table_columns_menu
          id="stop-list"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "column-0", label: gettext("Name")},
            %{key: "column-1", label: gettext("Category")}
          ]}
        />
      </:more_actions>
      <:filters>
        <.filter_bar
          id="stop-list-filter-bar"
          form_id="stop-list-filter"
          query={@search}
          query_name="search"
          query_placeholder={gettext("Search products...")}
          reset_path={~p"/staff/b/#{@current_branch}/products/stops"}
          history_filters={%{category_id: @category_id}}
          active={@category_id != ""}
          compact
        >
          <:filter>
            <.select_control id="product-stop_list-category-id">
              <select
                id="product-stop_list-category-id"
                name="category_id"
                aria-label={gettext("Category")}
                class="staff-select staff-select-sm w-full sm:w-40"
              >
                <option value="">{gettext("All categories")}</option>
                <option
                  :for={category <- @categories}
                  value={category.id}
                  selected={@category_id == category.id}
                >
                  {category.name}
                </option>
              </select>
            </.select_control>
          </:filter>
        </.filter_bar>
      </:filters>
    </.page_toolbar>
    """
  end

  def staff_header_action(assigns) do
    ~H"""
    <.button
      :if={@can_edit}
      variant="primary"
      id="stop-add-products"
      type="button"
      class="staff-button-sm"
      phx-click={JS.push_focus() |> JS.push("open_picker")}
    >{gettext("Add products")}</.button>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <% path_fn = fn overrides -> stop_path(assigns, overrides) end %>
      <.table
        id="stop-list"
        rows={@streams.stopped_products}
        meta={@meta}
        path_fn={path_fn}
        show_column_chooser={false}
      >
        <:col :let={{_id, product}} label={gettext("Name")}>{product.name}</:col>
        <:col :let={{_id, product}} label={gettext("Category")}>
          {(product.category && product.category.name) || "—"}
        </:col>
        <:action :let={{_id, product}}>
          <.stop_control
            product={product}
            stops={Map.get(@stops, product.id, [])}
            can_edit={@can_edit}
          />
        </:action>
      </.table>
      <.empty_state
        :if={@meta.total_count == 0}
        title={
          if @search != "" or @category_id != "",
            do: gettext("No results"),
            else: gettext("No products")
        }
      />
      <div class="flex justify-end">
        <.pagination meta={@meta} path_fn={path_fn} />
      </div>
      <.live_component
        :if={@picker_open}
        module={DelivestWeb.Staff.ProductLive.ProductPicker}
        id="stop-picker"
        products={@picker_products}
        selected_ids={Stops.selected_ids(@picker_selection)}
        title={gettext("Add products")}
        on_save={fn ids -> send(self(), {:product_picker_confirmed, "stop-picker", ids}) end}
        on_cancel={fn -> send(self(), {:product_picker_cancelled, "stop-picker"}) end}
      />
    </div>
    """
  end
end
