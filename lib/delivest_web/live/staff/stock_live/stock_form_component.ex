defmodule DelivestWeb.Staff.StockLive.StockFormComponent do
  use DelivestWeb, :live_component

  alias Delivest.{Identity, Net, Media}
  alias Delivest.Net.Stock
  alias Phoenix.LiveView.JS

  import Ecto.Changeset

  import DelivestWeb.Staff.FoundationComponents,
    only: [form_section: 1, error_summary: 1, changeset_errors: 1]

  def update(%{picker_result: %{ids: ids}}, socket) do
    allowed = MapSet.new(Enum.map(socket.assigns.picker_products, & &1.id))
    id = Enum.find(ids, &MapSet.member?(allowed, &1))
    changeset = Ecto.Changeset.put_change(socket.assigns.form.source, :product_id, id)
    {:ok, socket |> assign(form: to_form(changeset), picker_open: false)}
  end

  def update(%{picker_cancelled: true}, socket), do: {:ok, assign(socket, picker_open: false)}

  @impl true
  def update(assigns, socket) do
    previous_stock_id = socket.assigns[:stock] && socket.assigns[:stock].id
    previous_action = socket.assigns[:action]
    socket = assign(socket, assigns)

    if uploaded_media = assigns[:uploaded_media] do
      changeset =
        socket.assigns.form.source
        |> Ecto.Changeset.put_change(:media_id, uploaded_media.id)

      {:ok,
       socket
       |> assign(:form, to_form(changeset))
       |> assign(:current_media, uploaded_media)
       |> assign(:show_upload_modal, false)}
    else
      new_stock_id = assigns.stock && assigns.stock.id

      if is_nil(socket.assigns[:form]) || previous_stock_id != new_stock_id ||
           previous_action != assigns.action do
        stock = assigns.stock

        form_data = if stock && stock.id, do: stock, else: %Stock{}
        changeset = Stock.changeset(form_data, %{})

        current_media = if stock && stock.media_id, do: Media.get_file(stock.media_id), else: nil

        picker_products =
          Net.stock_product_options(assigns.branch_id)

        socket =
          socket
          |> assign(:form, to_form(changeset))
          |> assign(:picker_products, picker_products)
          |> assign(:picker_open, false)
          |> assign(:current_media, current_media)
          |> assign(:show_upload_modal, false)

        {:ok, socket}
      else
        {:ok, socket}
      end
    end
  end

  @impl true
  def handle_event("validate", %{"stock" => params}, socket) do
    base_form = socket.assigns.form.source.data

    changeset =
      base_form
      |> Stock.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset))}
  end

  def handle_event("open_upload_modal", _, socket) do
    notify_parent({:open_upload_modal})
    {:noreply, socket}
  end

  def handle_event("close_modal", _, socket) do
    {:noreply, assign(socket, :show_upload_modal, false)}
  end

  def handle_event("open_product_picker", _, socket),
    do: {:noreply, assign(socket, picker_open: true)}

  def handle_event("clear_product", _, socket) do
    changeset = Ecto.Changeset.put_change(socket.assigns.form.source, :product_id, nil)
    {:noreply, assign(socket, form: to_form(changeset))}
  end

  @impl true
  def handle_event("save", %{"stock" => params}, socket) do
    save_stock_with_params(socket, socket.assigns.action, params)
  end

  defp save_stock_with_params(socket, :edit, params) do
    socket.assigns.form.source.data
    |> Stock.changeset(params)
    |> Map.put(:action, :update)
    |> do_save_stock(socket, :edit)
  end

  defp save_stock_with_params(socket, :new, params) do
    %Stock{}
    |> Stock.changeset(params)
    |> Map.put(:action, :insert)
    |> do_save_stock(socket, :new)
  end

  defp do_save_stock(%Ecto.Changeset{valid?: true} = changeset, socket, :edit) do
    params = to_params(changeset)

    case Net.update_stock(
           Identity.fresh_staff(socket.assigns.current_staff),
           changeset.data,
           params
         ) do
      {:ok, stock} ->
        notify_parent({:saved, stock})
        {:noreply, push_event(socket, "staff:form-saved", %{id: "stock-form"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("You don't have permission to perform this action."))
         |> assign(form: to_form(changeset))}
    end
  end

  defp do_save_stock(%Ecto.Changeset{valid?: true} = changeset, socket, :new) do
    params = to_params(changeset)
    branch_id = socket.assigns.branch_id

    case Net.create_stock(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id,
           params
         ) do
      {:ok, stock} ->
        notify_parent({:saved, stock})
        {:noreply, push_event(socket, "staff:form-saved", %{id: "stock-form"})}

      {:error, changeset_or_reason} ->
        {changeset, error_message} =
          case changeset_or_reason do
            %Ecto.Changeset{} = cs ->
              {cs, gettext("Please check the fields below.")}

            :forbidden ->
              cs =
                Stock.changeset(socket.assigns.stock || %Stock{}, params)
                |> Map.put(:action, :insert)

              {cs, gettext("You don't have permission to perform this action.")}

            _other_error ->
              cs =
                Stock.changeset(socket.assigns.stock || %Stock{}, params)
                |> Map.put(:action, :insert)

              {cs, gettext("Failed to save banner")}
          end

        {:noreply,
         socket
         |> put_flash(:error, error_message)
         |> assign(form: to_form(changeset))}
    end
  end

  defp do_save_stock(%Ecto.Changeset{valid?: false} = changeset, socket, _action) do
    {:noreply, assign(socket, form: to_form(changeset))}
  end

  defp to_params(changeset) do
    data = apply_changes(changeset)

    data
    |> Map.take([:text, :media_id, :is_active, :product_id])
    |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})

  @impl true
  def render(assigns) do
    id = assigns.form[:product_id].value
    linked_id = if Enum.any?(assigns.picker_products, &(&1.id == id)), do: id

    assigns =
      assign(assigns,
        linked_product_id: linked_id,
        unavailable: id not in [nil, ""] and is_nil(linked_id)
      )

    ~H"""
    <div class="h-full flex flex-col">
      <.form
        for={@form}
        id="stock-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty
        phx-submit="save"
        class="flex flex-col h-full"
      >
        <div class="flex-1 overflow-y-auto p-6 space-y-6">
          <.error_summary
            id="stock-error-summary"
            errors={changeset_errors(@form.source)}
            form_name={@form.name}
          />
          <.form_section id="stock-main-section" title={gettext("Banner")}>
            <input type="hidden" name={@form[:media_id].name} value={@form[:media_id].value} />

            <DelivestWeb.Staff.MediaComponents.image_field
              label={gettext("Banner Image")}
              media={@current_media}
              url={Media.get_url_from_file(@current_media)}
              target={@myself}
            />

            <.input
              field={@form[:text]}
              type="textarea"
              label={gettext("Description")}
              placeholder={gettext("Text on the banner...")}
            />

            <div>
              <input
                :if={!@unavailable}
                type="hidden"
                name="stock[product_id]"
                value={@linked_product_id || ""}
              />
              <p class="font-semibold">{gettext("Linked product")}</p>
              <p :if={@unavailable} class="text-warning">
                {gettext("Linked product is unpublished")}
              </p>
              <p :if={!@unavailable}>
                {Enum.find_value(@picker_products, fn p ->
                  if p.id == @linked_product_id, do: p.name
                end) || gettext("No product")}
              </p>
              <div class="flex gap-2">
                <.button
                  variant="outline"
                  type="button"
                  id="stock-open-product-picker"
                  phx-click={JS.push_focus() |> JS.push("open_product_picker", target: @myself)}
                  phx-target={@myself}
                >{gettext("+ Add product")}</.button>
                <.button
                  :if={@linked_product_id || @unavailable}
                  variant="outline"
                  type="button"
                  phx-click="clear_product"
                  phx-target={@myself}
                >{gettext("Remove")}</.button>
              </div>
              <p class="text-xs text-base-content/60 mt-1">
                {gettext("On the website the banner opens this product card.")}
              </p>
            </div>

            <.input field={@form[:is_active]} type="checkbox" label={gettext("Show on website")} />
            <p class="text-xs text-base-content/60">
              {gettext("Published banners appear on the website in their current order.")}
            </p>
          </.form_section>
        </div>

        <DelivestWeb.Staff.FoundationComponents.editor_actions id="stock-form-actions" patch={@patch} />
      </.form>
      <.live_component
        :if={@picker_open}
        module={DelivestWeb.Staff.ProductLive.ProductPicker}
        id="stock-product-picker"
        products={@picker_products}
        selected_ids={List.wrap(@linked_product_id) |> Enum.reject(&is_nil/1)}
        title={gettext("Linked product")}
        mode={:single}
        on_save={fn ids -> send_update(__MODULE__, id: @id, picker_result: %{ids: ids}) end}
        on_cancel={fn -> send_update(__MODULE__, id: @id, picker_cancelled: true) end}
      />
    </div>
    """
  end
end
