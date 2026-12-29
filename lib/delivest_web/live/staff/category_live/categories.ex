defmodule DelivestWeb.Staff.CategoryLive.Categories do
  use DelivestWeb, :live_view

  alias Delivest.{Identity, Net}
  alias Delivest.Net.Category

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
      <.page_toolbar id="categories-toolbar">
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
      </.page_toolbar>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <%= if @live_action == :products && @ordering_category do %>
        <div class="staff-card overflow-x-auto" data-slot="table-container">
          <table class="staff-table" data-slot="table">
            <thead>
              <tr>
                <th scope="col">{gettext("Product")}</th>
                <th scope="col">{gettext("Order")}</th>
                <th scope="col"><span class="sr-only">{gettext("Actions")}</span></th>
              </tr>
            </thead>
            <tbody id={"category-products-#{@ordering_category.id}"} phx-hook="SortableProducts">
              <tr
                :for={{product, index} <- Enum.with_index(@ordering_products)}
                id={"ordered-product-#{product.id}"}
                data-id={product.id}
                data-order={product.order}
              >
                <td>
                  <div class="flex items-center gap-2">
                    <span class="drag-handle cursor-grab p-1" aria-hidden="true">
                      <.icon name="hero-bars-3" class="size-4" />
                    </span>
                    {product.name}
                  </div>
                </td>
                <td>{index + 1}</td>
                <td>
                  <.move_buttons
                    row={product}
                    index={index}
                    count={length(@ordering_products)}
                    event="move_product"
                  />
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.empty_state
          :if={@ordering_products == []}
          title={gettext("No products in this category yet.")}
        />
      <% else %>
        <div class="staff-card overflow-x-auto" data-slot="table-container">
          <table class="staff-table" data-slot="table">
            <thead>
              <tr>
                <th scope="col">{gettext("Name")}</th>
                <th scope="col">{gettext("Order")}</th>
                <th scope="col"><span class="sr-only">{gettext("Actions")}</span></th>
              </tr>
            </thead>
            <tbody id="categories-list" phx-hook="SortableCategories">
              <tr
                :for={{category, index} <- Enum.with_index(@categories)}
                id={"category-row-#{category.id}"}
                data-id={category.id}
                data-order={category.order}
              >
                <td>
                  <div class="flex items-center gap-2">
                    <span
                      :if={Identity.can?(@current_staff, "categories.update")}
                      class="drag-handle cursor-grab p-1"
                      aria-hidden="true"
                    >
                      <.icon name="hero-bars-3" class="size-4" />
                    </span>
                    <.link navigate={
                      ~p"/staff/b/#{@current_branch}/products?#{%{filters: %{"0" => %{field: "category_id", op: "==", value: category.id}}}}"
                    }>{category.name}</.link>
                  </div>
                </td>
                <td>{index + 1}</td>
                <td>
                  <div class="flex flex-wrap items-center gap-1">
                    <.move_buttons
                      :if={Identity.can?(@current_staff, "categories.update")}
                      row={category}
                      index={index}
                      count={length(@categories)}
                      event="move_category"
                    />
                    <.button
                      :if={Identity.can?(@current_staff, "products.update")}
                      variant="icon"
                      patch={~p"/staff/b/#{@current_branch}/categories/#{category.id}/products"}
                      class="staff-button-sm"
                      title={gettext("Products order")}
                      aria-label={gettext("Products order") <> ": " <> category.name}
                    >
                      <.icon name="hero-queue-list" class="size-4" />
                    </.button>
                    <.button
                      :if={Identity.can?(@current_staff, "categories.update")}
                      variant="icon"
                      patch={~p"/staff/b/#{@current_branch}/categories/#{category.id}/edit"}
                      class="staff-button-sm"
                      title={gettext("Edit")}
                      aria-label={gettext("Edit %{name}", name: category.name)}
                    >
                      <.icon name="hero-pencil-square" class="size-4" />
                    </.button>
                    <.button
                      :if={Identity.can?(@current_staff, "categories.delete")}
                      variant="icon"
                      type="button"
                      phx-click="delete_click"
                      phx-value-id={category.id}
                      class="staff-button-sm text-error"
                      title={gettext("Delete")}
                      aria-label={gettext("Delete %{name}", name: category.name)}
                    >
                      <.icon name="hero-trash" class="size-4" />
                    </.button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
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

  defp move_buttons(assigns) do
    ~H"""
    <div class="inline-flex gap-1">
      <.button
        variant="icon"
        id={"#{@event}-up-#{@row.id}"}
        type="button"
        phx-click={@event}
        phx-value-id={@row.id}
        phx-value-direction="up"
        disabled={@index == 0}
        class="staff-button-sm"
        title={gettext("Move up")}
        aria-label={gettext("Move up") <> ": " <> @row.name}
      >
        <.icon name="hero-arrow-up" class="size-4" />
      </.button>
      <.button
        variant="icon"
        id={"#{@event}-down-#{@row.id}"}
        type="button"
        phx-click={@event}
        phx-value-id={@row.id}
        phx-value-direction="down"
        disabled={@index == @count - 1}
        class="staff-button-sm"
        title={gettext("Move down")}
        aria-label={gettext("Move down") <> ": " <> @row.name}
      >
        <.icon name="hero-arrow-down" class="size-4" />
      </.button>
    </div>
    """
  end
end
