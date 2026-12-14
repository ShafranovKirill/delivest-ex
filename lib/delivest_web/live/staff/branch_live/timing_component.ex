defmodule DelivestWeb.Staff.BranchLive.TimingComponent do
  use DelivestWeb, :live_component

  import DelivestWeb.Staff.FoundationComponents, only: [changeset_errors: 1]

  alias Delivest.Identity
  alias Delivest.Net.{Categories, Products}
  alias Delivest.Oms.OrderTiming
  alias DelivestWeb.Staff.BranchLive.SettingsActions

  @impl true
  def update(assigns, socket) do
    access = OrderTiming.editor_access(assigns.current_staff)
    assigns = Map.put(assigns, :access, access)

    if socket.assigns[:branch] && socket.assigns.branch.id == assigns.branch.id do
      {:ok, assign(socket, assigns)}
    else
      settings = OrderTiming.get(assigns.branch.id)

      params =
        OrderTiming.editor_values(
          settings,
          assigns.branch.info && assigns.branch.info.delivery_time
        )

      {categories, products} =
        if access.kitchen do
          {Categories.list_branch_categories(assigns.branch.id),
           Products.list_product_options_for_branch(assigns.branch.id)}
        else
          {[], []}
        end

      {:ok,
       socket
       |> assign(assigns)
       |> assign(
         categories: categories,
         products: products,
         product_names: Map.new(products, fn {name, id} -> {id, name} end),
         params: params,
         saved: params,
         product_ids:
           for({_name, id} <- products, Map.has_key?(params["product_minutes"], id), do: id),
         stale: false,
         advanced_open: false,
         errors: %{},
         form: to_form(params, as: "timing")
       )}
    end
  end

  @impl true
  def handle_event("change", %{"timing" => params}, socket) do
    {:noreply, socket |> assign(errors: %{}) |> put_params(params)}
  end

  def handle_event("toggle_advanced", _params, socket) do
    {:noreply, assign(socket, advanced_open: not socket.assigns.advanced_open)}
  end

  def handle_event("add_product", _params, socket) do
    id = socket.assigns.params["new_product_id"]
    known = Enum.any?(socket.assigns.products, fn {_name, product_id} -> product_id == id end)

    if known and id not in socket.assigns.product_ids do
      {:noreply, assign(socket, product_ids: socket.assigns.product_ids ++ [id])}
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_product", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> assign(product_ids: List.delete(socket.assigns.product_ids, id))
     |> put_params(Map.update!(socket.assigns.params, "product_minutes", &Map.delete(&1, id)))}
  end

  def handle_event("discard", _params, socket) do
    {:noreply,
     socket
     |> reset_saved(socket.assigns.saved)
     |> assign(stale: socket.assigns.stale)
     |> push_event("staff:settings-reset", %{id: "branch-timing-form"})}
  end

  def handle_event("save", %{"timing" => params}, socket) do
    params = Map.merge(socket.assigns.params, params)

    attrs =
      if params["mode"] == "calculated" do
        params
        |> Map.put(
          "category_minutes",
          only_present(params["category_minutes"], Enum.map(socket.assigns.categories, & &1.id))
        )
        |> Map.put(
          "product_minutes",
          only_present(params["product_minutes"], socket.assigns.product_ids)
        )
        |> Map.delete("new_product_id")
      else
        Map.take(params, ["mode", "fixed_delivery_minutes"])
      end

    changes = Map.reject(attrs, fn {key, value} -> value == socket.assigns.saved[key] end)

    case OrderTiming.update_from_editor(
           Identity.fresh_staff(socket.assigns.current_staff),
           socket.assigns.branch.id,
           changes,
           socket.assigns.saved
         ) do
      {:ok, settings} ->
        saved =
          OrderTiming.editor_values(settings, OrderTiming.fixed_minutes(socket.assigns.branch.id))

        {:noreply,
         socket
         |> reset_saved(saved)
         |> put_flash(:info, gettext("Order timing saved"))
         |> push_event("staff:form-saved", %{id: "branch-timing-form"})}

      {:error, :stale} ->
        {:noreply,
         socket
         |> assign(stale: true)
         |> put_params(params)
         |> put_flash(
           :error,
           gettext("Settings changed elsewhere. Review the latest data before retrying.")
         )
         |> push_event("staff:form-failed", %{id: "branch-timing-form"})}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_params(params)
         |> assign(errors: timing_errors(reason))
         |> put_flash(:error, gettext("Check the time settings"))
         |> push_event("staff:form-failed", %{id: "branch-timing-form"})}
    end
  end

  defp reset_saved(socket, saved) do
    ids =
      for {_name, id} <- socket.assigns.products,
          Map.has_key?(saved["product_minutes"], id),
          do: id

    socket
    |> assign(stale: false, saved: saved, product_ids: ids, errors: %{})
    |> put_params(Map.put(saved, "new_product_id", ""))
  end

  defp only_present(values, ids) when is_map(values),
    do: Map.take(values, ids) |> Map.reject(fn {_id, minutes} -> minutes in [nil, ""] end)

  defp only_present(_, _), do: %{}

  defp put_params(socket, params) do
    merged = Map.merge(socket.assigns.params, params)
    assign(socket, params: merged, form: to_form(merged, as: "timing"))
  end

  defp timing_errors(%Ecto.Changeset{} = changeset),
    do: changeset_errors(%{changeset | action: :update})

  defp timing_errors(_reason), do: %{}

  defp field_errors(errors, name), do: List.wrap(errors[name])

  defp settings_defaults(saved, access, categories, products) do
    fields = if access.kitchen or access.travel, do: ~w(mode fixed_delivery_minutes), else: []
    fields = if access.travel, do: ["travel_minutes" | fields], else: fields
    defaults = Map.take(saved, fields)

    defaults =
      if access.kitchen do
        defaults
        |> Map.merge(Map.take(saved, ~w(kitchen_minutes packing_minutes)))
        |> Map.put(
          "category_minutes",
          Map.take(saved["category_minutes"], Enum.map(categories, & &1.id))
        )
        |> Map.put(
          "product_minutes",
          Map.take(saved["product_minutes"], Enum.map(products, &elem(&1, 1)))
        )
      else
        defaults
      end

    defaults
    |> Enum.flat_map(fn
      {name, overrides} when is_map(overrides) ->
        Enum.map(overrides, fn {id, value} -> {"timing[#{name}][#{id}]", value} end)

      {name, value} ->
        [{"timing[#{name}]", value}]
    end)
    |> Map.new()
    |> Jason.encode!()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.link
        :if={@stale}
        id="timing-reload"
        href={~p"/staff/branches/#{@branch.slug}/edit/timing"}
        class="staff-button staff-button-outline"
      >{gettext("Reload settings")}</.link>
      <.form
        for={@form}
        id="branch-timing-form"
        phx-target={@myself}
        phx-change="change"
        phx-submit="save"
        data-staff-dirty="save"
        data-staff-settings="timing"
        data-staff-settings-defaults={settings_defaults(@saved, @access, @categories, @products)}
        class="space-y-5"
      >
        <section class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6">
          <h2 class="text-lg font-semibold">{gettext("Customer delivery estimate")}</h2>
          <p class="text-sm text-base-content/70">
            {gettext("Choose how the time shown to customers is calculated.")}
          </p>
          <div class="grid gap-3 sm:grid-cols-2">
            <label class={[
              "cursor-pointer rounded-box border p-4",
              @params["mode"] == "fixed" && "border-primary bg-primary/5"
            ]}>
              <input
                id="timing-mode-fixed"
                disabled={not (@access.kitchen or @access.travel)}
                type="radio"
                name="timing[mode]"
                value="fixed"
                checked={@params["mode"] == "fixed"}
                class="staff-radio staff-radio-sm mr-2"
              />
              <span class="font-medium">{gettext("One delivery time")}</span>
              <span class="mt-1 block text-sm text-base-content/65">{gettext(
                "Show one full time from order to handover for every delivery."
              )}</span>
            </label>
            <label class={[
              "cursor-pointer rounded-box border p-4",
              @params["mode"] == "calculated" && "border-primary bg-primary/5"
            ]}>
              <input
                id="timing-mode-calculated"
                disabled={not (@access.kitchen or @access.travel)}
                type="radio"
                name="timing[mode]"
                value="calculated"
                checked={@params["mode"] == "calculated"}
                class="staff-radio staff-radio-sm mr-2"
              />
              <span class="font-medium">{gettext("Calculated time")}</span>
              <span class="mt-1 block text-sm text-base-content/65">{gettext(
                "Kitchen time plus the time to deliver to the address."
              )}</span>
            </label>
          </div>
          <.input
            disabled={not (@access.kitchen or @access.travel)}
            id={@form[:fixed_delivery_minutes].id}
            name={@form[:fixed_delivery_minutes].name}
            value={@form[:fixed_delivery_minutes].value}
            errors={field_errors(@errors, "delivery_time")}
            type="number"
            min="1"
            max="600"
            label={gettext("Full delivery time, minutes")}
          />
          <.input
            :if={@params["mode"] == "calculated" and Identity.can?(@current_staff, "delivery.read")}
            disabled={not @access.travel}
            id={@form[:travel_minutes].id}
            name={@form[:travel_minutes].name}
            value={@form[:travel_minutes].value}
            errors={field_errors(@errors, "timing_travel_minutes")}
            type="number"
            min="1"
            max="600"
            label={gettext("Courier travel time, minutes")}
          />
          <p
            :if={@params["mode"] == "calculated" and Identity.can?(@current_staff, "delivery.read")}
            class="text-sm text-base-content/60"
          >
            {gettext(
              "In calculated mode, courier time runs from the order being ready to handover. A zone may have its own courier time."
            )}
          </p>
        </section>

        <section
          :if={@params["mode"] == "calculated" and @access.kitchen}
          data-staff-settings-products
          class="space-y-5 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
        >
          <div>
            <h2 class="text-lg font-semibold">{gettext("Kitchen estimate")}</h2>
            <p class="text-sm text-base-content/70">
              {gettext(
                "Enter times for categories. Add a product only when it differs from its category."
              )}
            </p>
          </div>
          <div class="overflow-hidden rounded-box border border-base-300">
            <table class="staff-table staff-table-sm table-fixed w-full">
              <colgroup><col /><col class="w-28" /></colgroup>
              <thead class="bg-base-200/70">
                <tr>
                  <th scope="col" class="whitespace-normal">{gettext("Category")}</th><th scope="col">
                    {gettext("Minutes")}
                  </th>
                </tr>
              </thead>
              <tbody>
                <tr class="bg-primary/10">
                  <th scope="row" class="whitespace-normal">
                    <label for="timing_kitchen_minutes" class="font-semibold">
                      {gettext("Default preparation time")}
                      <span class="block text-xs font-normal text-base-content/65">{gettext(
                        "From starting preparation until the order is ready for handover."
                      )}</span>
                    </label>
                  </th>
                  <td>
                    <.input
                      id="timing_kitchen_minutes"
                      name="timing[kitchen_minutes]"
                      value={@params["kitchen_minutes"]}
                      errors={field_errors(@errors, "timing_kitchen_minutes")}
                      type="number"
                      min="1"
                      max="600"
                      required
                      phx-debounce="blur"
                      aria-label={gettext("Default preparation time, minutes")}
                      class="staff-input w-full min-w-0"
                    />
                  </td>
                </tr>
                <tr :for={category <- @categories}>
                  <th scope="row" class="whitespace-normal break-words font-normal">
                    <label for={"timing-category-#{category.id}"}>{category.name}</label>
                  </th>
                  <td>
                    <.input
                      id={"timing-category-#{category.id}"}
                      name={"timing[category_minutes][#{category.id}]"}
                      value={@params["category_minutes"][category.id]}
                      errors={field_errors(@errors, "timing_category_minutes")}
                      type="number"
                      min="1"
                      max="600"
                      placeholder={to_string(@params["kitchen_minutes"])}
                      phx-debounce="blur"
                      aria-label={
                        gettext("Preparation time for %{name}, minutes", name: category.name)
                      }
                      class="staff-input w-full min-w-0"
                    />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <p class="text-xs text-base-content/65">
            {gettext("Leave a category blank to use the default time.")}
          </p>
          <div class="border-t border-base-200 pt-4 space-y-3">
            <h3 class="font-semibold">{gettext("Product exceptions")}</h3>
            <p class="text-sm text-base-content/70">
              {gettext(
                "Add only products whose preparation time differs from their category. A blank value inherits the category time."
              )}
            </p>
            <.table
              :if={@product_ids != []}
              id="timing-product-exceptions"
              rows={@product_ids}
              show_column_chooser={false}
            >
              <:col :let={id} label={gettext("Product")}>
                <label for={"timing-product-#{id}"}>{@product_names[id]}</label>
              </:col>
              <:col :let={id} label={gettext("Minutes")}>
                <.input
                  id={"timing-product-#{id}"}
                  name={"timing[product_minutes][#{id}]"}
                  value={@params["product_minutes"][id]}
                  errors={field_errors(@errors, "timing_product_minutes")}
                  type="number"
                  min="1"
                  max="600"
                  phx-debounce="blur"
                  aria-label={
                    gettext("Preparation time for %{name}, minutes", name: @product_names[id])
                  }
                />
              </:col>
              <:action :let={id}>
                <.button
                  type="button"
                  phx-click="remove_product"
                  phx-target={@myself}
                  phx-value-id={id}
                  class="staff-button staff-button-ghost staff-icon-button"
                  aria-label={gettext("Remove time for %{name}", name: @product_names[id])}
                ><.icon name="hero-x-mark" class="size-4" /></.button>
              </:action>
            </.table>
            <div class="flex flex-wrap gap-2">
              <.select_control id="timing-add-product">
                <select
                  id="timing-add-product"
                  name="timing[new_product_id]"
                  class="staff-select flex-1 min-w-36"
                >
                  <option value="">{gettext("Choose product")}</option>
                  <option
                    :for={{name, id} <- @products}
                    :if={id not in @product_ids}
                    value={id}
                    selected={@params["new_product_id"] == id}
                  >
                    {name}
                  </option>
                </select>
              </.select_control>
              <button
                id="timing-add-product-button"
                type="button"
                phx-click="add_product"
                phx-target={@myself}
                class="staff-button staff-button-outline"
              >{gettext("Add product")}</button>
            </div>
          </div>
          <details
            id="timing-advanced"
            open={@advanced_open}
            class="rounded-box border border-base-300 bg-base-100 p-4"
          >
            <summary
              phx-click="toggle_advanced"
              phx-target={@myself}
              class="cursor-pointer font-medium"
            >
              {gettext("Advanced")}
            </summary>
            <div class="mt-4 max-w-xs space-y-2">
              <.input
                id={@form[:packing_minutes].id}
                name={@form[:packing_minutes].name}
                value={@form[:packing_minutes].value}
                errors={field_errors(@errors, "timing_packing_minutes")}
                type="number"
                min="0"
                max="120"
                label={gettext("Additional buffer, minutes")}
              />
              <p class="text-xs text-base-content/65">
                {gettext(
                  "Optional extra time added after the kitchen estimate; leave 0 if not needed."
                )}
              </p>
            </div>
          </details>
        </section>
        <SettingsActions.bar
          :if={@access.kitchen or @access.travel}
          form_id="branch-timing-form"
          save_id="timing-save"
          target={@myself}
        />
      </.form>
    </div>
    """
  end
end
