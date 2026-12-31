defmodule DelivestWeb.Staff.ProductLive.Products do
  use DelivestWeb, :live_view

  alias Delivest.{Gateway, Identity, Media, Money, Net}
  alias Delivest.Net.{Combos, Modifiers, Product, ProductCrmIds, Stops}
  alias DelivestWeb.Staff.ProductLive.ProductFormComponent

  import DelivestWeb.Staff.ProductLive.StopControl, only: [stop_control: 1]
  import DelivestWeb.Staff.FoundationComponents, only: [filter_bar: 1, bulk_action_bar: 1]

  on_mount {DelivestWeb.Hooks.Permission, "products.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id
    categories = Net.staff_category_options(socket.assigns.current_staff, branch_id)

    if connected?(socket) and branch_id do
      Delivest.Net.Products.subscribe_branch(branch_id)
    end

    {:ok,
     socket
     |> assign(
       product_to_delete: nil,
       branch_id: branch_id,
       categories: categories,
       search: "",
       selected_category_id: nil,
       selected_status: nil,
       selected_ids: [],
       bulk_delete_open: false,
       form_version: 0,
       crm_menu: Gateway.crm?(socket.assigns.current_branch, :menu),
       stops: Stops.by_product(branch_id),
       stopped_filter: false,
       params: %{}
     )
     |> stream(:products, [])}
  end

  @impl true
  def handle_params(params, url, socket) do
    current_url =
      url || socket.assigns[:current_url] ||
        ~p"/staff/b/#{socket.assigns.current_branch}/products"

    branch_id = socket.assigns.branch_id
    flop_params = prepare_flop_params(params)
    stopped_filter = params["stopped"] == "true"

    case Net.list_staff_products_for_branch(
           socket.assigns.current_staff,
           branch_id,
           flop_params,
           preload: [:category, :external_ids],
           only_ids: if(stopped_filter, do: MapSet.to_list(Stops.stopped_ids(branch_id)))
         ) do
      {:ok, {products, meta}} ->
        canonical_page =
          DelivestWeb.Staff.PaginationPolicy.page(
            params["page"],
            meta.total_count,
            meta.page_size
          )

        canonical_size = DelivestWeb.Staff.PaginationPolicy.size(params["page_size"])

        if canonical_page != meta.current_page or
             (params["page_size"] && to_string(canonical_size) != to_string(params["page_size"])) do
          {:noreply,
           push_patch(socket,
             to:
               DelivestWeb.Staff.PaginationPolicy.canonical_url(
                 current_url,
                 canonical_page,
                 canonical_size
               )
           )}
        else
          socket =
            socket
            |> assign(
              params: params,
              current_url: current_url,
              stopped_filter: stopped_filter,
              meta: meta,
              page_products: products,
              page_product_ids: MapSet.new(Enum.map(products, & &1.id)),
              selected_ids: [],
              bulk_delete_open: false,
              search: Map.get(params, "search", ""),
              selected_category_id: Flop.Filter.get_value(meta.flop.filters, :category_id),
              selected_status: Flop.Filter.get_value(meta.flop.filters, :is_active)
            )
            |> stream(:products, products, reset: true)
            |> apply_action(socket.assigns.live_action, params)

          {:noreply, socket}
        end

      {:error, :forbidden} ->
        {:noreply, clear_revoked_catalog(socket)}

      {:error, _meta} ->
        {:noreply, push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/products")}
    end
  end

  defp prepare_flop_params(params) do
    params =
      Map.put(
        params,
        "page_size",
        DelivestWeb.Staff.PaginationPolicy.size(params["page_size"])
      )

    case Map.get(params, "search") do
      val when val in [nil, ""] ->
        params

      val ->
        filters = Map.get(params, "filters", %{})
        next_idx = map_size(filters)

        new_filters =
          Map.put(filters, to_string(next_idx), %{
            "field" => "name",
            "op" => "ilike_and",
            "value" => val
          })

        Map.put(params, "filters", new_filters)
    end
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: gettext("Products list"), product: nil)
  end

  defp apply_action(socket, :new, _params) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "products.create"
       ) and
         not socket.assigns.crm_menu do
      assign(socket, page_title: gettext("Create product"), product: %Product{})
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to create products."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/products")
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "products.update"
       ) do
      case Net.staff_product(socket.assigns.current_staff, socket.assigns.branch_id, id,
             preload: [:category, :external_ids]
           ) do
        {:ok, product} ->
          assign(socket,
            page_title: gettext("Edit product"),
            product: ProductCrmIds.load(product, socket.assigns.current_branch.id)
          )

        _ ->
          push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/products")
      end
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to edit products."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/products")
    end
  end

  defp apply_action(socket, :show, %{"id" => id}) do
    case Net.staff_product(socket.assigns.current_staff, socket.assigns.branch_id, id,
           preload: [:category, :external_ids]
         ) do
      {:ok, product} ->
        assign(socket,
          page_title: product.name,
          product: ProductCrmIds.load(product, socket.assigns.branch_id),
          detail_media: Media.get_file(product.media_id),
          detail_combos:
            if(product.is_combo, do: combo_rows(product, socket.assigns.branch_id), else: []),
          detail_modifiers: if(product.is_combo, do: [], else: modifier_rows(product)),
          detail_tags: Enum.filter(Net.list_product_tags(), &(&1.id in product.tags))
        )

      _ ->
        push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/products")
    end
  end

  def handle_event("select_products", params, socket) do
    ids =
      if Net.staff_catalog_authorized?(
           socket.assigns.current_staff,
           socket.assigns.branch_id,
           "products.delete"
         ) and
           not socket.assigns.crm_menu do
        ids = params |> Map.get("ids") |> List.wrap() |> Enum.uniq()

        if Enum.all?(
             ids,
             &(is_binary(&1) and MapSet.member?(socket.assigns.page_product_ids, &1))
           ),
           do: ids,
           else: []
      else
        []
      end

    {:noreply, assign(socket, selected_ids: ids, bulk_delete_open: false)}
  end

  def handle_event("select_product_page", _, socket) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "products.delete"
       ) and
         not socket.assigns.crm_menu do
      {:noreply,
       socket
       |> assign(
         selected_ids: MapSet.to_list(socket.assigns.page_product_ids),
         bulk_delete_open: false
       )
       |> stream(:products, socket.assigns.page_products, reset: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("clear_selection", _params, socket) do
    socket = assign(socket, selected_ids: [], bulk_delete_open: false)
    handle_params(socket.assigns.params, nil, socket)
  end

  def handle_event("filter", params, socket) do
    search = params["search"]
    category_id = params["category_id"]
    is_active = parse_boolean_status(params["is_active"])
    stopped = if params["is_active"] == "stopped", do: "true"

    filters =
      []
      |> maybe_add_filter(:category_id, "==", category_id)
      |> maybe_add_filter(:is_active, "==", is_active)
      |> map_to_flop_format()

    query_params =
      build_query_params(socket.assigns, %{
        "search" => search,
        "filters" => filters,
        "stopped" => stopped,
        "page" => 1
      })

    {:noreply,
     push_patch(socket,
       to: ~p"/staff/b/#{socket.assigns.current_branch}/products?#{query_params}"
     )}
  end

  def handle_event("stop", %{"id" => id, "period" => period}, socket)
      when period in ~w(today until_resumed) do
    result =
      Stops.stop(
        socket.assigns.current_staff,
        socket.assigns.branch_id,
        id,
        String.to_existing_atom(period)
      )

    handle_stop_result(socket, result)
  end

  def handle_event("resume", %{"id" => id}, socket) do
    result = Stops.resume(socket.assigns.current_staff, socket.assigns.branch_id, id)
    handle_stop_result(socket, result)
  end

  def handle_event("update_page_size", %{"page_size" => size}, socket) do
    params = build_query_params(socket.assigns, %{"page_size" => size, "page" => 1})

    {:noreply,
     push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/products?#{params}")}
  end

  def handle_event("delete_click", %{"id" => id}, socket) do
    with true <-
           Net.staff_catalog_authorized?(
             socket.assigns.current_staff,
             socket.assigns.branch_id,
             "products.delete"
           ),
         false <- socket.assigns.crm_menu,
         {:ok, product} <-
           Net.staff_product(socket.assigns.current_staff, socket.assigns.branch_id, id) do
      {:noreply, assign(socket, product_to_delete: product)}
    else
      _ ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("You don't have permission to delete products."))
         |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/products")}
    end
  end

  def handle_event("confirm_delete", _, %{assigns: %{crm_menu: true}} = socket) do
    {:noreply, assign(socket, product_to_delete: nil)}
  end

  def handle_event("confirm_delete", _, %{assigns: %{product_to_delete: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_delete", _, %{assigns: %{product_to_delete: product}} = socket) do
    case Net.soft_delete_product(Identity.fresh_staff(socket.assigns.current_staff), product) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Product deleted successfully"))
         |> assign(product_to_delete: nil)
         |> push_patch(
           to:
             ~p"/staff/b/#{socket.assigns.current_branch}/products?#{build_query_params(socket.assigns, %{})}"
         )}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("Failed to delete product"))}
    end
  end

  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, product_to_delete: nil)}
  end

  def handle_event("bulk_delete_click", _, socket) do
    {:noreply,
     assign(socket,
       bulk_delete_open:
         socket.assigns.selected_ids != [] and not socket.assigns.crm_menu and
           Net.staff_catalog_authorized?(
             socket.assigns.current_staff,
             socket.assigns.branch_id,
             "products.delete"
           )
     )}
  end

  def handle_event("cancel_bulk_delete", _, socket) do
    {:noreply, assign(socket, bulk_delete_open: false)}
  end

  def handle_event("confirm_bulk_delete", _, %{assigns: %{crm_menu: true}} = socket) do
    {:noreply, assign(socket, bulk_delete_open: false)}
  end

  def handle_event(
        "confirm_bulk_delete",
        _,
        %{assigns: %{bulk_delete_open: true, selected_ids: [_ | _]}} =
          socket
      ) do
    %{branch_id: branch_id, selected_ids: ids} = socket.assigns
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    ids =
      if Enum.all?(ids, &MapSet.member?(socket.assigns.page_product_ids, &1)), do: ids, else: []

    case Net.soft_delete_products(staff, branch_id, ids) do
      {:ok, deleted} ->
        {:noreply,
         socket
         |> assign(selected_ids: [], bulk_delete_open: false)
         |> put_flash(
           :info,
           gettext("Products deleted: %{count}; failed: %{failed}",
             count: length(deleted),
             failed: length(ids) - length(deleted)
           )
         )
         |> push_patch(
           to:
             ~p"/staff/b/#{socket.assigns.current_branch}/products?#{build_query_params(socket.assigns, %{})}"
         )}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> assign(bulk_delete_open: false)
         |> put_flash(:error, gettext("You don't have permission to delete products."))}
    end
  end

  def handle_event("confirm_bulk_delete", _, socket) do
    {:noreply, assign(socket, bulk_delete_open: false)}
  end

  @impl true
  def handle_event("cancel_media_upload", _params, socket) do
    {:noreply, assign(socket, show_upload_modal: false)}
  end

  @impl true
  def handle_info({ProductFormComponent, {:saved, product}}, socket) do
    action = socket.assigns.live_action

    msg =
      case action do
        :new -> gettext("Product created successfully")
        :edit -> gettext("Product updated successfully")
        _ -> gettext("Product saved successfully")
      end

    socket = put_flash(socket, :info, msg)

    if action == :new do
      {:noreply, push_patch(socket, to: product_list_path(socket.assigns))}
    else
      {:noreply, push_navigate(socket, to: product_list_path(socket.assigns, product.id))}
    end
  end

  @impl true
  def handle_info(
        {DelivestWeb.StudioLive.MediaUploadComponent, {:saved, results}},
        socket
      ) do
    case Enum.find(results, &match?({:ok, _file}, &1)) do
      {:ok, media_file} ->
        send_update(ProductFormComponent,
          id: (socket.assigns[:product] && socket.assigns.product.id) || :new,
          uploaded_media: media_file
        )

        {:noreply,
         socket
         |> assign(show_upload_modal: false)
         |> put_flash(:info, gettext("Image uploaded successfully"))}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Failed to upload image"))}
    end
  end

  @impl true
  def handle_info(:stops_changed, socket) do
    socket = assign(socket, stops: Stops.by_product(socket.assigns.branch_id))

    if socket.assigns.live_action == :edit,
      do: {:noreply, socket},
      else: handle_params(socket.assigns.params, nil, socket)
  end

  @impl true
  def handle_info(:catalog_changed, socket) do
    if socket.assigns.live_action == :edit,
      do: {:noreply, socket},
      else: handle_params(socket.assigns.params, nil, socket)
  end

  @impl true
  def handle_info({event, _product}, %{assigns: %{live_action: :index}} = socket)
      when event in [:product_created, :product_updated, :product_deleted] do
    handle_params(socket.assigns.params, nil, socket)
  end

  @impl true
  def handle_info({:product_created, _product}, socket) do
    refresh_catalog_event(socket)
  end

  @impl true
  def handle_info({:product_updated, _product}, socket) do
    refresh_catalog_event(socket)
  end

  @impl true
  def handle_info({:product_deleted, _product}, socket) do
    refresh_catalog_event(socket)
  end

  @impl true
  def handle_info({ProductFormComponent, {:open_upload_modal}}, socket) do
    {:noreply, assign(socket, show_upload_modal: true)}
  end

  @impl true
  def handle_info({ProductFormComponent, :reload_requested}, socket) do
    socket =
      socket
      |> apply_action(:edit, %{"id" => socket.assigns.product.id})
      |> assign(:form_version, socket.assigns.form_version + 1)

    {:noreply, socket}
  end

  defp refresh_catalog_event(socket) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "products.read"
       ) do
      if socket.assigns.live_action in [:edit, :new],
        do: {:noreply, socket},
        else: handle_params(socket.assigns.params, nil, socket)
    else
      {:noreply, clear_revoked_catalog(socket)}
    end
  end

  defp clear_revoked_catalog(socket) do
    socket
    |> assign(
      page_products: [],
      page_product_ids: MapSet.new(),
      selected_ids: [],
      product: nil,
      product_to_delete: nil,
      categories: [],
      bulk_delete_open: false
    )
    |> stream(:products, [], reset: true)
    |> redirect(to: ~p"/staff")
  end

  defp maybe_add_filter(filters, _field, _op, val) when val in [nil, ""], do: filters

  defp maybe_add_filter(filters, field, op, val) do
    [%{"field" => to_string(field), "op" => op, "value" => val} | filters]
  end

  defp map_to_flop_format(list_of_filters) do
    list_of_filters
    |> Enum.with_index()
    |> Map.new(fn {filter, idx} -> {to_string(idx), filter} end)
  end

  defp handle_stop_result(socket, {:ok, _}), do: {:noreply, socket}

  defp handle_stop_result(socket, {:error, :forbidden}),
    do: {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

  defp handle_stop_result(socket, _error),
    do: {:noreply, put_flash(socket, :error, gettext("Failed to update the stop list"))}

  defp parse_boolean_status("true"), do: true
  defp parse_boolean_status("false"), do: false
  defp parse_boolean_status(_), do: nil

  defp with_indexed_map(list) do
    list
    |> Enum.map(fn
      %Flop.Filter{} = f -> Map.from_struct(f)
      f -> f
    end)
    |> Enum.with_index()
    |> Map.new(fn {f, idx} -> {to_string(idx), f} end)
  end

  defp build_query_params(assigns, overrides) do
    meta = assigns.meta

    order_by =
      meta.flop.order_by
      |> List.wrap()
      |> Enum.map(&to_string/1)

    order_directions =
      meta.flop.order_directions
      |> List.wrap()
      |> Enum.map(&to_string/1)

    filters_for_query =
      meta.flop.filters
      |> List.wrap()
      |> Enum.reject(fn filter ->
        filter.field == :name and filter.op == :ilike_and and filter.value == assigns.search
      end)
      |> Enum.map(fn
        %Flop.Filter{} = f -> Map.from_struct(f)
        f -> f
      end)
      |> with_indexed_map()

    overrides =
      if Map.has_key?(overrides, "order_by"), do: Map.put(overrides, "page", 1), else: overrides

    %{
      "search" => assigns.search,
      "page" => meta.current_page,
      "page_size" => meta.page_size,
      "order_by" => order_by,
      "order_directions" => order_directions,
      "filters" => filters_for_query,
      "stopped" => if(assigns.stopped_filter, do: "true")
    }
    |> Map.merge(overrides)
    |> Enum.reject(fn {_, v} -> is_nil(v) or v == "" or v == [] or v == %{} end)
    |> Map.new()
  end

  defp product_list_path(assigns, product_id \\ nil) do
    path = ~p"/staff/b/#{assigns.current_branch}/products?#{build_query_params(assigns, %{})}"
    if product_id, do: path <> "#product-row-#{product_id}", else: path
  end

  defp combo_rows(product, branch_id) do
    names = Map.new(Combos.options(branch_id, product.id), fn {name, id} -> {id, name} end)

    for group <- Combos.load(product.id), option <- group.options do
      %{
        group: group.name,
        name: Map.get(names, option.component_product_id, "—"),
        price: option.price
      }
    end
  end

  defp modifier_rows(product) do
    group_ids = MapSet.new(Modifiers.group_ids(product.id))
    Enum.filter(Modifiers.list_groups(), &MapSet.member?(group_ids, &1.id))
  end

  defp product_details(assigns) do
    product = assigns.product

    assigns =
      assign(assigns, :facts, [
        {gettext("Category"), product.category && product.category.name},
        {gettext("Price"), Money.format(product.price)},
        {gettext("Old price"), product.old_price && Money.format(product.old_price)},
        {gettext("Quantity"), product.quantity && "#{product.quantity} #{gettext("pcs")}"},
        {gettext("Weight"),
         product.weight &&
           "#{product.weight} #{if product.measure_unit == :ml, do: gettext("ml"), else: gettext("g")}"},
        {gettext("Calories"), product.calories},
        {gettext("Proteins"), product.proteins},
        {gettext("Fats"), product.fats},
        {gettext("Carbohydrates"), product.carbohydrates},
        {gettext("Created At"), Calendar.strftime(product.inserted_at, "%d.%m.%Y")}
      ])

    ~H"""
    <article id="product-details-content" class="space-y-5">
      <img
        :if={@media}
        src={Media.thumb_url_from_file(@media)}
        alt={@product.name}
        class="max-h-48 w-auto rounded-lg object-contain"
      />
      <div class="flex flex-wrap items-center gap-2">
        <span class="staff-badge staff-badge-outline">
          {if @product.is_active, do: gettext("Active"), else: gettext("Inactive")}
        </span>
        <.stop_control
          id="product-detail-stop"
          product={@product}
          stops={@stops}
          can_edit={false}
          show_actions={false}
        />
      </div>
      <p :if={@product.description not in [nil, ""]} class="whitespace-pre-line">
        {@product.description}
      </p>
      <dl class="grid grid-cols-2 gap-4">
        <div :for={{label, value} <- @facts} :if={!is_nil(value)}>
          <dt class="text-sm text-base-content/70">{label}</dt>
          <dd class="font-medium">{value}</dd>
        </div>
      </dl>
      <section :if={@combos != []} aria-labelledby="product-components-heading">
        <h3 id="product-components-heading" class="mb-2 font-semibold">
          {gettext("Combo components")}
        </h3>
        <.table id="product-detail-combos" rows={@combos}>
          <:col :let={row} label={gettext("Group")}>{row.group}</:col>
          <:col :let={row} label={gettext("Dish")}>{row.name}</:col>
          <:col :let={row} label={gettext("Surcharge")}>{row.price}</:col>
        </.table>
      </section>
      <section :if={@modifiers != [] or @tags != []} aria-labelledby="product-links-heading">
        <h3 id="product-links-heading" class="mb-2 font-semibold">{gettext("Links")}</h3>
        <.table
          id="product-detail-links"
          rows={
            Enum.map(@modifiers, &{gettext("Modifiers"), &1.name}) ++
              Enum.map(@tags, &{gettext("Tags"), &1.name})
          }
        >
          <:col :let={{kind, _name}} label={gettext("Type")}>{kind}</:col>
          <:col :let={{_kind, name}} label={gettext("Name")}>{name}</:col>
        </.table>
      </section>
      <section :if={map_size(@product.crm_ids) > 0} aria-labelledby="product-external-ids-heading">
        <h3 id="product-external-ids-heading" class="mb-2 font-semibold">{gettext("External ID")}</h3>
        <.table id="product-detail-external-ids" rows={Enum.sort(@product.crm_ids)}>
          <:col :let={{provider, _value}} label={gettext("External systems")}>{provider}</:col>
          <:col :let={{_provider, value}} label={gettext("External ID")}>{value}</:col>
        </.table>
      </section>
    </article>
    """
  end

  defp product_columns do
    [
      %{label: nil},
      %{label: gettext("Name"), sort: "name"},
      %{label: gettext("Category")},
      %{label: gettext("Price"), sort: "price"},
      %{label: gettext("Quantity")},
      %{label: gettext("Weight")},
      %{label: gettext("Status")},
      %{label: gettext("Stop list")},
      %{label: gettext("Description"), secondary: true},
      %{label: gettext("Media"), secondary: true},
      %{label: gettext("External ID"), secondary: true},
      %{label: gettext("Created At"), sort: "inserted_at", secondary: true}
    ]
  end

  def staff_back_item(%{live_action: action} = assigns) when action in [:new, :edit] do
    product_id = if action == :edit && assigns.product, do: assigns.product.id

    %{label: gettext("Products"), path: product_list_path(assigns, product_id)}
  end

  def staff_back_item(%{live_action: :show}), do: false

  def staff_back_item(_assigns), do: false

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar
      :if={@live_action not in [:new, :edit]}
      id="products-toolbar"
      more_id="product-more-actions"
    >
      <:filters>
        <.filter_bar
          id="products-filter-bar"
          form_id="products-filter"
          query={@search}
          query_name="search"
          query_placeholder={gettext("Search products...")}
          reset_path={~p"/staff/b/#{@current_branch}/products"}
          history_filters={
            %{
              category_id: @selected_category_id,
              is_active: if(@stopped_filter, do: "stopped", else: @selected_status)
            }
          }
          active={@selected_category_id != nil or @selected_status != nil or @stopped_filter}
          compact
        >
          <:filter>
            <div class="flex w-full min-w-0 items-center gap-2 flex-wrap sm:w-auto sm:flex-nowrap">
              <div class="product-filter-select">
                <.select_control id="product-products-category-id">
                  <select
                    id="product-products-category-id"
                    name="category_id"
                    aria-label={gettext("Category")}
                    class="staff-select staff-select-sm"
                  >
                    <option value="" selected={is_nil(@selected_category_id)}>
                      {gettext("All categories")}
                    </option>
                    <%= for cat <- @categories do %>
                      <option value={cat.id} selected={@selected_category_id == cat.id}>
                        {cat.name}
                      </option>
                    <% end %>
                  </select>
                </.select_control>
              </div>
              <div class="product-filter-select">
                <.select_control id="product-products-is-active">
                  <select
                    id="product-products-is-active"
                    name="is_active"
                    aria-label={gettext("Status")}
                    class="staff-select staff-select-sm"
                  >
                    <option value="" selected={is_nil(@selected_status) && !@stopped_filter}>
                      {gettext("All statuses")}
                    </option>
                    <option value="true" selected={@selected_status == true}>
                      {gettext("Active")}
                    </option>
                    <option value="false" selected={@selected_status == false}>
                      {gettext("Inactive")}
                    </option>
                    <option value="stopped" selected={@stopped_filter}>
                      {gettext("In stop list")}
                    </option>
                  </select>
                </.select_control>
              </div>
            </div>
          </:filter>
        </.filter_bar>
      </:filters>
      <:more_actions>
        <.button
          variant="outline"
          id="product-operations-link"
          navigate={
            ~p"/staff/b/#{@current_branch}/products/operations?#{build_query_params(assigns, %{})}"
          }
          class="staff-dropdown-item staff-button-sm justify-start"
        >
          <.icon name="hero-wrench-screwdriver" class="size-4" /> {gettext("Product operations")}
        </.button>
        <.button
          :if={Identity.can?(@current_staff, "products.create") and not @crm_menu}
          variant="outline"
          id="bulk-add-products"
          navigate={~p"/staff/b/#{@current_branch}/products/bulk"}
          class="staff-dropdown-item staff-button-sm justify-start"
        >
          <.icon name="hero-plus" class="size-4" /> {gettext("Bulk add")}
        </.button>
        <details class="product-columns-disclosure w-full border-t border-base-300 pt-1">
          <%!-- admin-ui-guard: specialized native details summary preserves column chooser disclosure semantics. --%>
          <summary class="staff-dropdown-item cursor-pointer">
            <.icon name="hero-adjustments-horizontal" class="size-4" /> {gettext("Visible columns")}
            <.icon name="chevron-right" class="staff-dropdown-disclosure ml-auto size-4" />
          </summary>
          <.table_column_chooser
            id="products"
            columns={product_columns()}
            staff_id={to_string(@current_staff.id)}
            list_id="products"
            compact
            min_one
          />
        </details>
      </:more_actions>
    </.page_toolbar>
    """
  end

  def staff_header_action(assigns) do
    ~H"""
    <%= if @live_action in [:new, :edit] do %>
      <.button
        variant="primary"
        type="submit"
        form="product-form"
        data-staff-save={if @live_action == :new, do: "create", else: "edit"}
      >{if @live_action == :new, do: gettext("Create Product"), else: gettext("Save")}</.button>
    <% else %>
      <.button
        :if={Identity.can?(@current_staff, "products.create") and not @crm_menu}
        variant="primary"
        id="create-product"
        patch={~p"/staff/b/#{@current_branch}/products/new?#{build_query_params(assigns, %{})}"}
        class="staff-button-sm"
        aria-label={gettext("Create Product")}
      >
        <.icon name="hero-plus" class="size-4" />
        {gettext("Create")}
      </.button>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <%= if @live_action in [:new, :edit] do %>
        <div
          id="product-edit-page"
          class="staff-card mx-auto max-w-4xl"
          data-slot="card"
        >
          <.live_component
            :if={@product}
            module={ProductFormComponent}
            id={@product.id || :new}
            action={@live_action}
            readonly={false}
            product={@product}
            branch_id={@branch_id}
            current_branch={@current_branch}
            current_staff={@current_staff}
            form_version={@form_version}
            patch={product_list_path(assigns, @product.id)}
          />
        </div>
      <% else %>
        <% path_fn = fn overrides ->
          ~p"/staff/b/#{@current_branch}/products?#{build_query_params(assigns, overrides)}"
        end %>

        <form id="product-selection" phx-change="select_products"></form>
        <div
          :if={
            Identity.can?(@current_staff, "products.delete") and not @crm_menu and
              MapSet.size(@page_product_ids) > 0
          }
          class="mb-3 flex flex-wrap items-center gap-2 sm:hidden"
        >
          <.button
            variant="outline"
            id="product-select-page"
            type="button"
            phx-click="select_product_page"
            class="staff-button-sm"
          >{gettext("Select all on this page")}</.button>
          <span class="text-sm text-base-content/70">
            {gettext("%{count} products on this page", count: MapSet.size(@page_product_ids))}
          </span>
        </div>

        <.table
          id="products"
          show_column_chooser={false}
          rows={@streams.products}
          meta={@meta}
          path_fn={path_fn}
          staff_id={to_string(@current_staff.id)}
          list_id="products"
          sticky_leading
        >
          <:select_header>
            <input
              :if={Identity.can?(@current_staff, "products.delete") and not @crm_menu}
              id="product-select-page-header"
              type="checkbox"
              checked={
                length(@selected_ids) == MapSet.size(@page_product_ids) and @selected_ids != []
              }
              aria-label={
                if length(@selected_ids) == MapSet.size(@page_product_ids) and @selected_ids != [],
                  do: gettext("Clear selection"),
                  else: gettext("Select all on this page")
              }
              aria-checked={
                if @selected_ids != [] and length(@selected_ids) < MapSet.size(@page_product_ids),
                  do: "mixed"
              }
              phx-click={
                if length(@selected_ids) == MapSet.size(@page_product_ids) and @selected_ids != [],
                  do: "clear_selection",
                  else: "select_product_page"
              }
              class="staff-checkbox staff-checkbox-sm"
            />
          </:select_header>
          <:col
            :let={{_id, prod}}
            label=""
          >
            <input
              :if={Identity.can?(@current_staff, "products.delete") and not @crm_menu}
              type="checkbox"
              id={"product-select-#{prod.id}"}
              name="ids[]"
              value={prod.id}
              form="product-selection"
              checked={prod.id in @selected_ids}
              class="staff-checkbox staff-checkbox-sm"
              aria-label={gettext("Select %{name}", name: prod.name)}
            />
          </:col>

          <:action :let={{_id, prod}}>
            <div :if={
              Identity.can?(@current_staff, "products.update") or
                (Identity.can?(@current_staff, "products.delete") and not @crm_menu)
            }>
              <.button
                variant="icon"
                id={"product-row-more-#{prod.id}"}
                type="button"
                popovertarget={"product-row-actions-#{prod.id}"}
                data-slot="dropdown-menu-trigger"
                aria-haspopup="menu"
                aria-expanded="false"
                phx-mounted={JS.ignore_attributes(["aria-expanded"])}
                aria-controls={"product-row-actions-#{prod.id}"}
                class="staff-button-sm"
                aria-label={gettext("Actions for %{name}", name: prod.name)}
                title={gettext("Actions")}
                style={"anchor-name: --product-actions-#{prod.id}"}
              ><.icon name="hero-ellipsis-horizontal" class="size-5" /></.button>
              <.action_menu_content
                id={"product-row-actions-#{prod.id}"}
                popover="auto"
                aria-labelledby={"product-row-more-#{prod.id}"}
                class="staff-row-dropdown w-44"
                style={"position-anchor: --product-actions-#{prod.id}; top: anchor(bottom); right: anchor(right); bottom: auto; left: auto; margin: .25rem 0 0; position-try-fallbacks: flip-block; background: var(--staff-popover-color, var(--color-base-100))"}
              >
                <.link
                  :if={Identity.can?(@current_staff, "products.update")}
                  id={"product-edit-#{prod.id}"}
                  navigate={
                    ~p"/staff/b/#{@current_branch}/products/#{prod.id}/edit?#{build_query_params(assigns, %{})}"
                  }
                  class="staff-dropdown-item"
                  aria-label={gettext("Edit %{name}", name: prod.name)}
                >
                  <.icon name="hero-pencil-square" class="size-4" /> {gettext("Edit")}
                </.link>
                <.button
                  :if={Identity.can?(@current_staff, "products.delete") and not @crm_menu}
                  id={"product-delete-#{prod.id}"}
                  type="button"
                  phx-click="delete_click"
                  phx-value-id={prod.id}
                  variant="danger"
                  class="staff-dropdown-item"
                  aria-label={gettext("Delete %{name}", name: prod.name)}
                >
                  <.icon name="hero-trash" class="size-4" /> {gettext("Delete")}
                </.button>
              </.action_menu_content>
            </div>
          </:action>

          <:col :let={{_id, prod}} label={gettext("Name")} sort="name">
            <.link
              id={"product-row-#{prod.id}"}
              patch={
                ~p"/staff/b/#{@current_branch}/products/#{prod.id}?#{build_query_params(assigns, %{})}"
              }
              class="font-bold hover:underline scroll-mt-24"
            >{prod.name}</.link>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Category")}>
            <span>{(prod.category && prod.category.name) || "—"}</span>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Price")} sort="price" numeric>
            <div class="font-mono">{Money.format(prod.price)}</div>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Quantity")} numeric>
            <span class="font-mono">
              <%= if prod.quantity do %>
                {prod.quantity} {gettext("pcs")}
              <% else %>
                —
              <% end %>
            </span>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Weight")} numeric>
            <span class="font-mono">
              <%= if prod.weight do %>
                {prod.weight} {if prod.measure_unit == :ml, do: gettext("ml"), else: gettext("g")}
              <% else %>
                —
              <% end %>
            </span>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Status")}>
            <span class="product-status whitespace-nowrap" data-active={to_string(prod.is_active)}>
              <span class="product-status-dot" aria-hidden="true"></span>
              {if prod.is_active, do: gettext("Active"), else: gettext("Inactive")}
            </span>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Stop list")}>
            <.stop_control
              product={prod}
              stops={Map.get(@stops, prod.id, [])}
              can_edit={Identity.can?(@current_staff, "stops.update")}
              compact={true}
            />
          </:col>

          <:col :let={{_id, prod}} label={gettext("Description")} secondary>
            <%= if prod.description && prod.description != "" do %>
              <span class="text-xs">{gettext("Specified")}</span>
            <% else %>
              <span class="text-xs opacity-40">—</span>
            <% end %>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Media")} secondary>
            <%= if prod.media_id do %>
              <span class="text-xs whitespace-nowrap">{gettext("Has photo")}</span>
            <% else %>
              <span class="text-xs opacity-40">—</span>
            <% end %>
          </:col>

          <:col :let={{_id, prod}} label={gettext("External ID")} secondary>
            <%= if Enum.any?(prod.external_ids, &(&1.branch_id == @branch_id)) do %>
              <span class="text-xs">{gettext("Specified")}</span>
            <% else %>
              <span class="text-xs opacity-40">—</span>
            <% end %>
          </:col>

          <:col :let={{_id, prod}} label={gettext("Created At")} sort="inserted_at" secondary>
            <span class="text-sm opacity-60">{Calendar.strftime(prod.inserted_at, "%d.%m.%Y")}</span>
          </:col>
        </.table>

        <.empty_state
          :if={@page_products == []}
          title={
            if (@search != "" or @selected_category_id) || @selected_status != nil || @stopped_filter,
              do: gettext("No results"),
              else: gettext("No products")
          }
        />
        <div class="flex justify-end">
          <.pagination meta={@meta} path_fn={path_fn} />
        </div>

        <.bulk_action_bar
          id="product-selection-bar"
          count={length(@selected_ids)}
          clear_event="clear_selection"
        >
          <.button
            :if={Identity.can?(@current_staff, "products.create")}
            variant="outline"
            navigate={~p"/staff/b/#{@current_branch}/products/operations?#{[ids: @selected_ids]}"}
            class="staff-button-sm"
          >Копировать выбранные</.button>
          <.button
            :if={Identity.can?(@current_staff, "products.delete") and not @crm_menu}
            variant="outline"
            phx-click="bulk_delete_click"
            type="button"
            class="staff-button-sm text-error hover:bg-error/10"
          >
            <.icon name="hero-trash" class="size-4" />
            {gettext("Delete")}
          </.button>
        </.bulk_action_bar>

        <.slide_over
          :if={@live_action == :show and @product}
          id="product-details"
          show={true}
          mobile_drawer
          return_focus_id={"product-row-#{@product.id}"}
          wide
          title={@page_title}
          on_close={JS.patch(product_list_path(assigns, @product.id))}
        >
          <.product_details
            product={@product}
            media={@detail_media}
            combos={@detail_combos}
            modifiers={@detail_modifiers}
            tags={@detail_tags}
            stops={Map.get(@stops, @product.id, [])}
          />
          <div class="mt-6 flex justify-end gap-2">
            <.button
              variant="outline"
              id="product-back-to-list"
              patch={product_list_path(assigns, @product.id)}
            >{gettext("Back to products")}</.button>
            <.button
              :if={Identity.can?(@current_staff, "products.update")}
              variant="primary"
              id="product-edit-link"
              navigate={
                ~p"/staff/b/#{@current_branch}/products/#{@product.id}/edit?#{build_query_params(assigns, %{})}"
              }
            >{gettext("Edit")}</.button>
          </div>
        </.slide_over>
      <% end %>

      <%= if assigns[:show_upload_modal] do %>
        <.live_component
          module={DelivestWeb.StudioLive.MediaUploadComponent}
          id="product-media-upload"
          user_id={@current_staff.id}
          media_group_name={@current_branch.id}
          upload_type="image"
          context="product"
          is_private={false}
        />
      <% end %>

      <.modal
        id="delete-product-modal"
        show={@product_to_delete != nil}
        title={gettext("Delete Product")}
        description={
          gettext(
            "Delete %{name}? Its category, tags, modifiers and other linked settings will no longer appear with this product. This action cannot be easily undone.",
            name: @product_to_delete && @product_to_delete.name
          )
        }
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_delete")}
        on_confirm={JS.push("confirm_delete")}
      />

      <.modal
        id="bulk-delete-products-modal"
        show={@bulk_delete_open}
        title={gettext("Delete selected products")}
        description={
          gettext("Delete %{count} selected products? This action cannot be easily undone.",
            count: length(@selected_ids)
          )
        }
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_bulk_delete")}
        on_confirm={JS.push("confirm_bulk_delete")}
      />
    </div>
    """
  end
end
