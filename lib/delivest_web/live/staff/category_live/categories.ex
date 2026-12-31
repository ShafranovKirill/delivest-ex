defmodule DelivestWeb.Staff.CategoryLive.Categories do
  use DelivestWeb, :live_view

  alias Delivest.{Identity, Net}
  alias Delivest.Net.Category
  import DelivestWeb.Staff.FoundationComponents, only: [status_badge: 1]

  on_mount {DelivestWeb.Hooks.Permission, "categories.read"}

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff
    branch_id = socket.assigns.current_branch.id

    categories =
      staff_categories(staff, branch_id)

    {:ok,
     socket
     |> assign(
       branch_id: branch_id,
       categories: categories,
       category: nil,
       category_to_delete: nil,
       ordering_category: nil,
       ordering_products: []
     )}
  end

  @impl true
  def handle_params(params, _url, socket) do
    staff = socket.assigns.current_staff
    branch_id = socket.assigns.branch_id

    case Net.list_staff_categories_for_branch(staff, branch_id) do
      {:error, :forbidden} ->
        {:noreply, clear_revoked_catalog(socket)}

      categories ->
        socket =
          assign(socket, categories: categories, ordering_category: nil, ordering_products: [])

        {:noreply, apply_action(socket, socket.assigns.live_action, params)}
    end
  end

  defp apply_action(socket, :new, _params) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "categories.create"
       ) do
      assign(socket, page_title: gettext("Create category"), category: %Category{})
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to create category."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/categories")
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "categories.update"
       ) do
      case Net.staff_category(socket.assigns.current_staff, socket.assigns.branch_id, id) do
        {:ok, category} ->
          assign(socket, page_title: gettext("Edit category"), category: category)

        _ ->
          push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/categories")
      end
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to edit category."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/categories")
    end
  end

  defp apply_action(socket, :products, %{"id" => id}) do
    if Net.staff_catalog_authorized?(
         socket.assigns.current_staff,
         socket.assigns.branch_id,
         "products.update"
       ) do
      case Net.staff_category(socket.assigns.current_staff, socket.assigns.branch_id, id) do
        {:ok, category} ->
          assign(socket,
            page_title: gettext("Products order"),
            category: nil,
            ordering_category: category,
            ordering_products:
              Net.staff_category_products(
                socket.assigns.current_staff,
                socket.assigns.branch_id,
                category.id
              )
          )

        _ ->
          push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/categories")
      end
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to edit products."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/categories")
    end
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: gettext("Categories"), category: nil)
  end

  @impl true
  def handle_event(
        "reorder_category",
        %{"id" => id, "above_order" => above_order, "below_order" => below_order},
        socket
      ) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    branch_id = socket.assigns.branch_id

    with {:ok, category} <- Net.staff_category(staff, socket.assigns.branch_id, id),
         {:ok, _updated} <- Net.update_category_order(staff, category, above_order, below_order) do
      categories = staff_categories(staff, branch_id)
      {:noreply, assign(socket, categories: categories)}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("Failed to reorder category"))}
    end
  end

  @impl true
  def handle_event(
        "reorder_product",
        %{"id" => id, "above_order" => above_order, "below_order" => below_order},
        %{assigns: %{ordering_category: %Category{} = category}} = socket
      ) do
    %{branch_id: branch_id} = socket.assigns
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    with %Net.Product{} = product <-
           Enum.find(socket.assigns.ordering_products, &(&1.id == id)),
         {:ok, _updated} <- Net.update_product_order(staff, product, above_order, below_order) do
      {:noreply,
       assign(socket,
         ordering_products: Net.staff_category_products(staff, branch_id, category.id)
       )}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("Failed to reorder product"))}
    end
  end

  def handle_event("reorder_product", _params, socket), do: {:noreply, socket}

  def handle_event("move_category", %{"id" => id, "direction" => direction}, socket) do
    move_row(socket, socket.assigns.categories, "reorder_category", id, direction)
  end

  def handle_event("move_product", %{"id" => id, "direction" => direction}, socket) do
    move_row(socket, socket.assigns.ordering_products, "reorder_product", id, direction)
  end

  @impl true
  def handle_event("delete_click", %{"id" => id}, socket) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    if Net.staff_catalog_authorized?(staff, socket.assigns.branch_id, "categories.delete") do
      case Net.staff_category(staff, socket.assigns.branch_id, id) do
        {:ok, category} -> {:noreply, assign(socket, category_to_delete: category)}
        _ -> {:noreply, socket}
      end
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  @impl true
  def handle_event(
        "confirm_delete",
        _,
        %{assigns: %{category_to_delete: category, branch_id: branch_id} = assigns} = socket
      ) do
    case Net.delete_category(Identity.fresh_staff(assigns.current_staff), category) do
      {:ok, _} ->
        categories = staff_categories(assigns.current_staff, branch_id)

        {:noreply,
         socket
         |> put_flash(:info, gettext("Category deleted"))
         |> assign(categories: categories, category_to_delete: nil)}

      _ ->
        {:noreply,
         socket |> put_flash(:error, gettext("Delete failed")) |> assign(category_to_delete: nil)}
    end
  end

  @impl true
  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, category_to_delete: nil)}
  end

  @impl true
  def handle_info(
        {DelivestWeb.Staff.CategoryLive.CategoryFormComponent, {:saved, _category}},
        socket
      ) do
    branch_id = socket.assigns.branch_id

    # Перезагружаем актуальный отсортированный список категорий
    categories = staff_categories(socket.assigns.current_staff, branch_id)

    {:noreply,
     socket
     |> put_flash(:info, gettext("Category saved successfully"))
     |> assign(categories: categories)}
  end

  defp staff_categories(staff, branch_id) do
    case Net.list_staff_categories_for_branch(staff, branch_id) do
      categories when is_list(categories) -> categories
      _ -> []
    end
  end

  defp clear_revoked_catalog(socket) do
    socket
    |> assign(
      categories: [],
      category: nil,
      category_to_delete: nil,
      ordering_category: nil,
      ordering_products: []
    )
    |> redirect(to: ~p"/staff")
  end

  defp move_row(socket, rows, event, id, direction) do
    index = Enum.find_index(rows, &(&1.id == id))
    offset = %{"up" => -1, "down" => 1}[direction]

    if index && offset && (index + offset) in 0..(length(rows) - 1) do
      destination = index + offset
      remaining = List.delete_at(rows, index)
      above = if destination > 0, do: Enum.at(remaining, destination - 1)
      below = Enum.at(remaining, destination)

      handle_event(
        event,
        %{
          "id" => id,
          "above_order" => above && above.order,
          "below_order" => below && below.order
        },
        socket
      )
    else
      {:noreply, socket}
    end
  end

  def staff_page_header(assigns) do
    ~H"""
    <%= if @live_action == :products && @ordering_category do %>
      <.page_header>
        <:actions>
          <.button
            variant="outline"
            patch={~p"/staff/b/#{@current_branch}/categories"}
          >
            {gettext("Back to categories")}
          </.button>
        </:actions>
      </.page_header>
    <% else %>
      <.page_toolbar id="categories-toolbar" more_icon_only>
        <:primary_action>
          <.button
            :if={Identity.can?(@current_staff, "categories.create")}
            variant="primary"
            patch={~p"/staff/b/#{@current_branch}/categories/new"}
            class="staff-button-sm"
          >
            {gettext("Create Category")}
          </.button>
        </:primary_action>
        <:more_actions>
          <.table_columns_menu
            id="categories-list"
            staff_id={to_string(@current_staff.id)}
            columns={[%{key: "status", label: gettext("Status")}]}
            min_one={false}
          />
        </:more_actions>
      </.page_toolbar>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        can_reorder_categories:
          Identity.can?(assigns.current_staff, "categories.update") and
            length(assigns.categories) > 1,
        can_reorder_products:
          Identity.can?(assigns.current_staff, "products.update") and
            length(assigns.ordering_products) > 1
      )

    ~H"""
    <div class="space-y-6">
      <%= if @live_action == :products && @ordering_category do %>
        <p
          :if={@can_reorder_products}
          class="text-sm text-base-content/70"
        >
          {gettext("Drag a row by the handle on the left to change its order.")}
        </p>
        <.table
          id={"category-products-#{@ordering_category.id}"}
          show_column_chooser={false}
          rows={@ordering_products}
          body_hook="SortableProducts"
          row_id={fn product -> "ordered-product-#{product.id}" end}
          row_attrs={fn product -> %{"data-id" => product.id, "data-order" => product.order} end}
        >
          <:col :let={product} label={gettext("Product")}>
            <div class="flex items-center gap-2">
              <.drag_handle
                :if={@can_reorder_products}
                id={"drag-product-#{product.id}"}
                event="move_product"
                name={product.name}
              />
              {product.name}
            </div>
          </:col>
        </.table>
        <.empty_state
          :if={@ordering_products == []}
          title={gettext("No products in this category yet.")}
        />
      <% else %>
        <p
          :if={@can_reorder_categories}
          class="text-sm text-base-content/70"
        >
          {gettext("Drag a row by the handle on the left to change its order.")}
        </p>
        <.table
          id="categories-list"
          show_column_chooser={false}
          rows={@categories}
          body_hook="SortableCategories"
          row_id={fn category -> "category-row-#{category.id}" end}
          row_attrs={fn category -> %{"data-id" => category.id, "data-order" => category.order} end}
        >
          <:col :let={category} key="name" label={gettext("Name")}>
            <div class="flex items-center gap-2">
              <.drag_handle
                :if={@can_reorder_categories}
                id={"drag-category-#{category.id}"}
                event="move_category"
                name={category.name}
              />
              <.link navigate={
                ~p"/staff/b/#{@current_branch}/products?#{%{filters: %{"0" => %{field: "category_id", op: "==", value: category.id}}}}"
              }>{category.name}</.link>
            </div>
          </:col>
          <:col :let={category} key="status" label={gettext("Status")}>
            <.status_badge
              id={"category-status-#{category.id}"}
              tone={if(category.is_active, do: :success, else: :muted)}
              label={if(category.is_active, do: gettext("Enabled"), else: gettext("Disabled"))}
            />
          </:col>
          <:action :let={category}>
            <div :if={
              Identity.can?(@current_staff, "products.update") or
                Identity.can?(@current_staff, "categories.update") or
                Identity.can?(@current_staff, "categories.delete")
            }>
              <.button
                variant="icon"
                id={"category-row-more-#{category.id}"}
                type="button"
                popovertarget={"category-row-actions-#{category.id}"}
                data-slot="dropdown-menu-trigger"
                aria-haspopup="menu"
                aria-expanded="false"
                phx-mounted={JS.ignore_attributes(["aria-expanded"])}
                aria-controls={"category-row-actions-#{category.id}"}
                class="staff-button-sm"
                aria-label={gettext("Actions") <> ": " <> category.name}
                title={gettext("Actions")}
                style={"anchor-name: --category-actions-#{category.id}"}
              ><.icon name="hero-ellipsis-horizontal" class="size-5" /></.button>
              <.action_menu_content
                id={"category-row-actions-#{category.id}"}
                popover="auto"
                aria-labelledby={"category-row-more-#{category.id}"}
                class="staff-row-dropdown w-44"
                style={"position-anchor: --category-actions-#{category.id}; top: anchor(bottom); right: anchor(right); bottom: auto; left: auto; margin: .25rem 0 0; position-try-fallbacks: flip-block; background: var(--staff-popover-color, var(--color-base-100))"}
              >
                <.link
                  :if={Identity.can?(@current_staff, "products.update")}
                  id={"category-products-link-#{category.id}"}
                  patch={~p"/staff/b/#{@current_branch}/categories/#{category.id}/products"}
                  class="staff-dropdown-item"
                >
                  <.icon name="hero-queue-list" class="size-4" /> {gettext("Products order")}
                </.link>
                <.link
                  :if={Identity.can?(@current_staff, "categories.update")}
                  id={"category-edit-#{category.id}"}
                  patch={~p"/staff/b/#{@current_branch}/categories/#{category.id}/edit"}
                  class="staff-dropdown-item"
                  aria-label={gettext("Edit %{name}", name: category.name)}
                >
                  <.icon name="hero-pencil-square" class="size-4" /> {gettext("Edit")}
                </.link>
                <.button
                  :if={Identity.can?(@current_staff, "categories.delete")}
                  id={"category-delete-#{category.id}"}
                  variant="outline"
                  type="button"
                  phx-click="delete_click"
                  phx-value-id={category.id}
                  class="staff-dropdown-item text-error"
                  aria-label={gettext("Delete %{name}", name: category.name)}
                >
                  <.icon name="hero-trash" class="size-4" /> {gettext("Delete")}
                </.button>
              </.action_menu_content>
            </div>
          </:action>
        </.table>
        <.empty_state :if={@categories == []} title={gettext("No categories")} />
      <% end %>

      <.slide_over
        id="category-slideover"
        show={@live_action in [:new, :edit]}
        title={@page_title}
        on_close={JS.patch(~p"/staff/b/#{@current_branch}/categories")}
      >
        <.live_component
          :if={@category}
          module={DelivestWeb.Staff.CategoryLive.CategoryFormComponent}
          id={@category.id || :new}
          action={@live_action}
          category={@category}
          branch_id={@branch_id}
          current_staff={@current_staff}
          patch={~p"/staff/b/#{@current_branch}/categories"}
        />
      </.slide_over>

      <.modal
        id="delete-modal"
        show={@category_to_delete != nil}
        title={gettext("Delete Category")}
        description={gettext("Are you sure you want to delete this category?")}
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_delete")}
        on_confirm={JS.push("confirm_delete")}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :name, :string, required: true

  defp drag_handle(assigns) do
    ~H"""
    <.button
      id={@id}
      variant="icon"
      type="button"
      class="drag-handle staff-button-sm shrink-0 cursor-grab touch-none border border-base-300 bg-base-200/60 text-base-content/70 active:cursor-grabbing"
      data-move-event={@event}
      title={gettext("Drag to reorder. Press Up or Down to move one place.")}
      aria-label={gettext("Reorder %{name}. Press Up or Down to move one place.", name: @name)}
    ><.icon name="grip-vertical" class="size-4" /></.button>
    """
  end
end
