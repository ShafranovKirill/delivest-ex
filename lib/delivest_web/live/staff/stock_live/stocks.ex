defmodule DelivestWeb.Staff.StockLive.Stocks do
  use DelivestWeb, :live_view

  alias Delivest.{Identity, Net}
  alias Delivest.Net.Stock
  alias DelivestWeb.Staff.StockLive.StockFormComponent
  import DelivestWeb.Staff.TableOrder, only: [drag_handle: 1]

  on_mount {DelivestWeb.Hooks.Permission, "stocks.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id

    {:ok,
     socket
     |> assign(
       stock_to_delete: nil,
       branch_id: branch_id,
       upload_attempt: nil,
       show_upload_modal: false,
       stocks: []
     )}
  end

  @impl true
  def handle_params(params, _url, socket) do
    branch_id = socket.assigns.branch_id
    socket = assign(socket, upload_attempt: nil, show_upload_modal: false)

    case Net.list_staff_stocks_for_branch(socket.assigns.current_staff, branch_id) do
      stocks when is_list(stocks) ->
        socket =
          socket
          |> assign(stocks: stocks)
          |> apply_action(socket.assigns.live_action, params)

        {:noreply, socket}

      {:error, _reason} ->
        {:noreply, leave_stocks(socket)}
    end
  end

  defp leave_stocks(socket) do
    socket
    |> assign(stocks: [], stock: nil, stock_to_delete: nil)
    |> push_navigate(to: ~p"/staff/branches")
  end

  defp reload_stocks(socket) do
    case Net.list_staff_stocks_for_branch(socket.assigns.current_staff, socket.assigns.branch_id) do
      stocks when is_list(stocks) -> assign(socket, stocks: stocks)
      _ -> leave_stocks(socket)
    end
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: gettext("Banners"), stock: nil)
  end

  defp apply_action(socket, :new, _params) do
    if Identity.can?(socket.assigns.current_staff, "stocks.create") do
      assign(socket, page_title: gettext("Create banner"), stock: %Stock{})
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to create banners."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/stocks")
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    if Identity.can?(socket.assigns.current_staff, "stocks.update") do
      case Enum.find(socket.assigns.stocks, &(&1.id == id)) do
        %Stock{} = stock ->
          assign(socket, page_title: gettext("Edit banner"), stock: stock)

        _ ->
          push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/stocks")
      end
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to edit banners."))
      |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/stocks")
    end
  end

  @impl true
  def handle_event(
        "reorder_stock",
        %{"id" => id, "above_id" => above, "below_id" => below},
        socket
      ) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    branch_id = socket.assigns.branch_id

    with %Stock{} = stock <- Enum.find(socket.assigns.stocks, &(&1.id == id)),
         {:ok, _updated} <- Net.update_stock_order(staff, stock, branch_id, {above, below}) do
      {:noreply, reload_stocks(socket)}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("Failed to reorder banner"))}
    end
  end

  def handle_event("reorder_stock", _, socket),
    do: {:noreply, put_flash(socket, :error, gettext("Failed to reorder banner"))}

  @impl true
  def handle_event("move_stock", %{"id" => id, "direction" => direction}, socket) do
    case DelivestWeb.Staff.TableOrder.move_payload(socket.assigns.stocks, id, direction) do
      nil -> {:noreply, socket}
      payload -> handle_event("reorder_stock", payload, socket)
    end
  end

  @impl true
  def handle_event("delete_click", %{"id" => id}, socket) do
    with true <- Identity.can?(socket.assigns.current_staff, "stocks.delete"),
         %Stock{} = stock <- Enum.find(socket.assigns.stocks, &(&1.id == id)) do
      {:noreply, assign(socket, stock_to_delete: stock)}
    else
      _ ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("You don't have permission to delete banners."))
         |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/stocks")}
    end
  end

  @impl true
  def handle_event(
        "confirm_delete",
        _,
        %{assigns: %{stock_to_delete: %Stock{} = stock}} = socket
      ) do
    case Net.delete_stock(Identity.fresh_staff(socket.assigns.current_staff), stock) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Banner deleted"))
         |> assign(stock_to_delete: nil)
         |> reload_stocks()}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("Failed to delete banner"))}
    end
  end

  def handle_event("confirm_delete", _, socket), do: {:noreply, socket}

  @impl true
  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, stock_to_delete: nil)}
  end

  @impl true
  def handle_event("cancel_media_upload", _params, socket) do
    {:noreply, assign(socket, show_upload_modal: false, upload_attempt: nil)}
  end

  @impl true
  def handle_info({StockFormComponent, {:saved, _stock}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Banner saved"))
     |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/stocks")}
  end

  @impl true
  def handle_info({StockFormComponent, {:open_upload_modal}}, socket) do
    {:noreply, assign(socket, show_upload_modal: true, upload_attempt: Ecto.UUID.generate())}
  end

  @impl true
  def handle_info(
        {DelivestWeb.StudioLive.MediaUploadComponent, {:saved, _results}},
        socket
      ) do
    {:noreply, socket}
  end

  @impl true
  def handle_info(
        {DelivestWeb.StudioLive.MediaUploadComponent, {:saved, attempt, "stock", results}},
        socket
      ) do
    if socket.assigns.show_upload_modal && attempt == socket.assigns.upload_attempt do
      handle_media_results(results, socket)
    else
      {:noreply, socket}
    end
  end

  defp handle_media_results(results, socket) do
    {successes, _errors} =
      Enum.split_with(results, fn
        {:ok, _} -> true
        _ -> false
      end)

    media_file =
      case List.first(successes) do
        {:ok, file} -> file
        _ -> nil
      end

    if media_file do
      form_component_id = (socket.assigns.stock && socket.assigns.stock.id) || :new

      send_update(StockFormComponent,
        id: form_component_id,
        uploaded_media: media_file
      )

      {:noreply,
       socket
       |> put_flash(:info, gettext("Image uploaded successfully"))
       |> assign(show_upload_modal: false, upload_attempt: nil)}
    else
      {:noreply, put_flash(socket, :error, gettext("Failed to upload image"))}
    end
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="banners-toolbar" more_icon_only>
      <:primary_action>
        <.button
          :if={Identity.can?(@current_staff, "stocks.create")}
          variant="primary"
          id="stock-create"
          patch={~p"/staff/b/#{@current_branch}/stocks/new"}
          class="staff-button-sm"
        >
          <.icon name="hero-plus" class="size-5" />
          {gettext("Create Banner")}
        </.button>
      </:primary_action>
      <:more_actions>
        <.table_columns_menu
          id="stocks-list"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "column-0", label: gettext("Preview")},
            %{key: "column-1", label: gettext("Description")},
            %{key: "column-2", label: gettext("Product")},
            %{key: "column-3", label: gettext("Status")}
          ]}
        />
      </:more_actions>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        can_reorder_stocks:
          Identity.can?(assigns.current_staff, "stocks.update") and length(assigns.stocks) > 1
      )

    ~H"""
    <div class="space-y-6">
      <p :if={@can_reorder_stocks} class="text-sm text-base-content/60">
        {gettext("Photos shown as stories on the website. Drag and drop to reorder.")}
      </p>
      <.table
        id="stocks-list"
        show_column_chooser={false}
        rows={@stocks}
        row_id={&"stock-#{&1.id}"}
        body_hook="SortableStocks"
        row_attrs={fn stock -> %{"data-id" => stock.id, "data-order" => stock.order} end}
        empty_title={gettext("No banners yet")}
      >
        <:col :let={stock} :if={@can_reorder_stocks} key="reorder" label="">
          <.drag_handle
            id={"drag-stock-#{stock.id}"}
            event="move_stock"
            name={if(stock.text in [nil, ""], do: gettext("Banner"), else: stock.text)}
          />
        </:col>
        <:col :let={stock} key="column-0" label={gettext("Preview")}>
          <div class="flex items-center gap-2">
            <div class="w-16 h-12 rounded-field bg-base-200 overflow-hidden shrink-0 border border-base-300 flex items-center justify-center">
              <%= if stock.media do %>
                <img
                  src={Delivest.Media.thumb_url_from_file(stock.media)}
                  alt=""
                  class="w-full h-full object-cover"
                />
              <% else %>
                <.icon name="hero-photo" class="w-6 h-6 opacity-30" />
              <% end %>
            </div>
          </div>
        </:col>
        <:col :let={stock} key="column-1" label={gettext("Description")}>
          <span class="font-medium text-base truncate">
            <%= if stock.text && stock.text != "" do %>
              {stock.text}
            <% else %>
              <span class="italic opacity-50">{gettext("No description")}</span>
            <% end %>
          </span>
        </:col>
        <:col :let={stock} key="column-2" label={gettext("Product")}>
          <span
            :if={match?(%Delivest.Net.Product{}, stock.product)}
            class="staff-badge staff-badge-ghost staff-badge-xs gap-1"
          >
            <.icon name="hero-link" class="size-3" />
            {stock.product.name}
          </span>
          <span
            :if={
              stock.is_active and
                match?(%Delivest.Net.Product{is_active: false}, stock.product)
            }
            class="staff-badge staff-badge-warning staff-badge-xs"
          >{gettext("Linked product is unpublished")}</span>
        </:col>
        <:col :let={stock} key="column-3" label={gettext("Status")}>
          <%= if stock.is_active do %>
            <span class="staff-badge staff-badge-success staff-badge-xs">{gettext("Active")}</span>
          <% else %>
            <span class="staff-badge staff-badge-error staff-badge-xs text-error-content">{gettext(
              "Inactive"
            )}</span>
          <% end %>
        </:col>
        <:action :let={stock}>
          <div class="flex items-center gap-1 sm:w-max">
            <.button
              :if={Identity.can?(@current_staff, "stocks.update")}
              variant="icon"
              id={"stock-edit-#{stock.id}"}
              patch={~p"/staff/b/#{@current_branch}/stocks/#{stock.id}/edit"}
              class="staff-button-sm text-info"
              title={gettext("Edit")}
              aria-label={gettext("Edit")}
            >
              <.icon name="hero-pencil-square" class="w-5 h-5" />
            </.button>

            <.button
              :if={Identity.can?(@current_staff, "stocks.delete")}
              variant="icon"
              type="button"
              phx-click="delete_click"
              phx-value-id={stock.id}
              class="staff-button-sm text-error"
              title={gettext("Delete")}
              aria-label={gettext("Delete")}
            >
              <.icon name="hero-trash" class="w-5 h-5" />
            </.button>
          </div>
        </:action>
      </.table>

      <.slide_over
        id="stock-slideover"
        return_focus_id={if @stock && @stock.id, do: "stock-edit-#{@stock.id}", else: "stock-create"}
        show={@live_action in [:new, :edit]}
        title={@page_title}
        on_close={JS.patch(~p"/staff/b/#{@current_branch}/stocks")}
      >
        <.live_component
          :if={@stock}
          module={StockFormComponent}
          id={@stock.id || :new}
          action={@live_action}
          stock={@stock}
          branch_id={@branch_id}
          current_staff={@current_staff}
          patch={~p"/staff/b/#{@current_branch}/stocks"}
        />
      </.slide_over>

      <%= if assigns[:show_upload_modal] do %>
        <.live_component
          module={DelivestWeb.StudioLive.MediaUploadComponent}
          id="stock-media-upload"
          user_id={@current_staff.id}
          media_group_name={@current_branch.id}
          upload_type="image"
          context="stock"
          reply_context={@upload_attempt}
          is_private={false}
        />
      <% end %>

      <.modal
        id="delete-stock-modal"
        show={@stock_to_delete != nil}
        title={gettext("Delete Banner")}
        description={
          gettext("Are you sure you want to delete this banner? This action cannot be undone.")
        }
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_delete")}
        on_confirm={JS.push("confirm_delete")}
      />
    </div>
    """
  end
end
