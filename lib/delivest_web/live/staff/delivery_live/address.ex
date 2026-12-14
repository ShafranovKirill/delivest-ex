defmodule DelivestWeb.Staff.DeliveryLive.Address do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents,
    only: [error_summary: 1, changeset_errors: 1, form_section: 1]

  alias Delivest.{Delivery, Identity}
  alias Delivest.Integrations.Dadata
  alias Delivest.Integrations.StaffAccess

  on_mount {DelivestWeb.Hooks.Permission, "delivery.read"}

  @impl true
  def mount(_params, _session, socket) do
    settings = Delivery.get_settings(socket.assigns.current_branch.id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Customer address selection"),
       can_edit:
         Identity.can?(Identity.fresh_staff(socket.assigns.current_staff), "delivery.update"),
       dadata_active: Dadata.active?()
     )
     |> assign_settings(settings)}
  end

  @impl true
  def handle_event("change", %{"address" => params}, socket) do
    params = Map.merge(socket.assigns.form.params, params)

    {:noreply,
     assign(socket,
       form: to_form(params, as: "address"),
       map_mode: params["map_address"] == "true"
     )}
  end

  def handle_event("save", %{"address" => params}, socket) do
    map_mode = params["map_address"] == "true"

    if map_mode and not Dadata.active?() do
      {:noreply,
       socket
       |> put_flash(:error, gettext("Configure DaData before enabling map selection."))
       |> push_event("staff:form-failed", %{id: "address-settings"})}
    else
      attrs =
        params
        |> Map.take(["map_address", "show_city", "operator_address"])
        |> Map.put("address_mode_set", true)

      case Delivery.update_settings(
             Identity.fresh_staff(socket.assigns.current_staff),
             socket.assigns.current_branch.id,
             attrs
           ) do
        {:ok, settings} ->
          {:noreply,
           socket
           |> assign_settings(settings)
           |> put_flash(:info, gettext("Settings saved"))
           |> push_event("staff:form-saved", %{id: "address-settings"})}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> assign(form: to_form(changeset, as: "address"))
           |> push_event("staff:form-failed", %{id: "address-settings"})}

        {:error, :forbidden} ->
          {:noreply,
           socket
           |> put_flash(:error, gettext("Permission denied"))
           |> push_event("staff:form-failed", %{id: "address-settings"})}
      end
    end
  end

  defp assign_settings(socket, settings) do
    params = %{
      "map_address" => to_string(settings.map_address != false),
      "show_city" => settings.show_city == true,
      "operator_address" => settings.operator_address == true
    }

    assign(socket,
      form: to_form(params, as: "address"),
      map_mode: settings.map_address != false,
      zone_mode: settings.mode == :zones
    )
  end

  defp integration_path(branch) do
    if StaffAccess.allowed?(:dadata),
      do: ~p"/staff/integrations/dadata?#{%{return_branch: branch.slug}}",
      else: ~p"/staff/settings/features?#{%{feature: "integration_dadata"}}"
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      title={gettext("Customer address selection")}
      back={~p"/staff/b/#{@current_branch}/delivery"}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-2xl">
      <.form
        for={@form}
        id="address-settings"
        phx-change="change"
        data-staff-dirty="save"
        phx-submit="save"
        class="space-y-5 rounded-lg border border-base-300 bg-base-100 p-4 sm:p-6"
      >
        <.error_summary
          id="address-settings-errors"
          errors={changeset_errors(@form.source)}
          form_name="address"
        />
        <.form_section
          id="address-method-section"
          title={gettext("How customers choose a delivery address")}
        >
          <fieldset data-slot="radio-group" class="grid gap-2 sm:grid-cols-2 sm:gap-3">
            <legend class="sr-only">{gettext("How customers choose a delivery address")}</legend>
            <label class="flex min-h-14 cursor-pointer items-center gap-3 rounded-box border border-base-300 px-4 py-3 text-sm font-medium has-checked:border-primary has-checked:bg-primary/5">
              <input
                type="radio"
                data-slot="radio-group-item"
                class="size-4 shrink-0 accent-primary"
                name="address[map_address]"
                value="true"
                checked={@map_mode}
                disabled={not @can_edit}
              />
              {gettext("On the map")}
            </label>
            <label class="flex min-h-14 cursor-pointer items-center gap-3 rounded-box border border-base-300 px-4 py-3 text-sm font-medium has-checked:border-primary has-checked:bg-primary/5">
              <input
                type="radio"
                data-slot="radio-group-item"
                class="size-4 shrink-0 accent-primary"
                name="address[map_address]"
                value="false"
                checked={not @map_mode}
                disabled={not @can_edit}
              />
              {gettext("Manually in the order form")}
            </label>
          </fieldset>

          <div :if={@map_mode} class="space-y-2 rounded-box bg-base-200/60 p-4 text-sm">
            <p>{gettext("Customers confirm their address on the map before checkout.")}</p>
            <p :if={not @dadata_active} role="alert" class="text-warning">
              {if Identity.can?(@current_staff, "admin"),
                do: gettext("Configure DaData before enabling map selection."),
                else: gettext("Ask a network administrator to connect address suggestions.")}
            </p>
            <.link
              :if={Identity.can?(@current_staff, "admin")}
              navigate={integration_path(@current_branch)}
              class="staff-link staff-link-primary"
            >
              {gettext("DaData integration settings")}
            </.link>
          </div>

          <div
            :if={not @map_mode}
            class="space-y-3 rounded-box bg-base-200/60 p-4 [&_.staff-checkbox]:shrink-0 [&_.staff-label-text]:whitespace-normal"
          >
            <.input
              field={@form[:show_city]}
              type="checkbox"
              label={gettext("Show city in the order form")}
              disabled={not @can_edit}
            />
            <.input
              field={@form[:operator_address]}
              type="checkbox"
              label={gettext("Allow customers to tell the address to an operator")}
              disabled={not @can_edit}
            />
            <p class="text-sm text-base-content/70">
              <span :if={@zone_mode}>
                {gettext(
                  "Manual addresses use the branch's flat delivery price. Your delivery zones stay saved for map mode."
                )}
              </span>
              <.link
                navigate={~p"/staff/b/#{@current_branch}/delivery/zones"}
                class="staff-link staff-link-primary"
              >
                {gettext("Edit delivery prices")}
              </.link>
            </p>
          </div>
        </.form_section>

        <div :if={@can_edit} class="flex justify-end border-t border-base-300 pt-4">
          <button
            type="submit"
            data-staff-save="edit"
            class="staff-button staff-button-primary min-h-12 w-full sm:w-auto sm:min-w-32"
            phx-disable-with={gettext("Saving...")}
          >
            {gettext("Save")}
          </button>
        </div>
      </.form>
    </div>
    """
  end
end
