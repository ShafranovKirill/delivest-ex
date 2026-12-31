defmodule DelivestWeb.Staff.DeliveryLive.Couriers do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents,
    only: [error_summary: 1, changeset_errors: 1, form_section: 1]

  alias Delivest.{Couriers, Identity}
  alias Delivest.Identity.Branch.CourierSettings

  on_mount {DelivestWeb.Hooks.Permission, "delivery.read"}

  @impl true
  def mount(_params, _session, socket) do
    settings = Couriers.settings(socket.assigns.current_branch.id) || %CourierSettings{}

    {:ok,
     socket
     |> assign(
       page_title: gettext("Branch couriers"),
       can_edit:
         Identity.can?(Identity.fresh_staff(socket.assigns.current_staff), "delivery.update")
     )
     |> assign_form(CourierSettings.changeset(settings, %{}))}
  end

  @impl true
  def handle_event("save", %{"couriers" => params}, socket) do
    case Identity.update_couriers(
           Identity.fresh_staff(socket.assigns.current_staff),
           socket.assigns.current_branch,
           params
         ) do
      {:ok, _branch} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "couriers-form"})
         |> push_navigate(to: ~p"/staff/b/#{socket.assigns.current_branch}/delivery")}

      {:error, :info, %Ecto.Changeset{}} ->
        {:noreply,
         socket
         |> assign_form(
           CourierSettings.changeset(
             Couriers.settings(socket.assigns.current_branch.id) || %CourierSettings{},
             params
           )
           |> Map.put(:action, :validate)
         )
         |> put_flash(:error, gettext("Failed to save"))
         |> push_event("staff:form-failed", %{id: "couriers-form"})}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign_form(
           CourierSettings.changeset(
             Couriers.settings(socket.assigns.current_branch.id) || %CourierSettings{},
             params
           )
           |> Map.put(:action, :validate)
         )
         |> put_flash(:error, gettext("Permission denied"))
         |> push_event("staff:form-failed", %{id: "couriers-form"})}
    end
  end

  defp assign_form(socket, changeset),
    do: assign(socket, form: to_form(changeset, as: "couriers"))

  defp sources, do: Enum.map(Couriers.providers(), fn {key, name} -> {name, key} end)

  defp searches do
    [
      {gettext("Manually"), :manual},
      {gettext("When cooking starts"), :preparing},
      {gettext("When the order is ready"), :ready}
    ]
  end

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/delivery"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={
        gettext(
          "Who delivers the orders and when the courier search starts. With Frontpad the delivery stays in Frontpad."
        )
      }
    >
      <:actions :if={@can_edit}>
        <.button
          variant="primary"
          type="submit"
          form="couriers-form"
          data-staff-save="edit"
          phx-disable-with={gettext("Saving...")}
        >{gettext("Save")}</.button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex flex-wrap items-center gap-3">
        <span :if={not Delivest.Features.enabled?("couriers", {:branch, @current_branch.id})}>
          {gettext("This capability is disabled")}
        </span>
        <.link
          :if={Identity.can?(@current_staff, "admin")}
          id="couriers-availability"
          navigate={
            ~p"/staff/settings/features?#{%{branch: @current_branch.slug, feature: "couriers"}}"
          }
          class="staff-link"
        >{gettext("Own courier availability")}</.link>
      </div>
      <.form
        for={@form}
        id="couriers-form"
        data-staff-dirty
        phx-submit="save"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <.error_summary
          id="couriers-form-errors"
          errors={changeset_errors(@form.source)}
          form_name="couriers"
        />
        <.form_section id="couriers-settings-section" title={gettext("Settings")}>
          <div class="grid gap-4 sm:grid-cols-2">
            <.input
              field={@form[:source]}
              type="select"
              label={gettext("Couriers")}
              options={sources()}
              disabled={not @can_edit}
            />
            <.input
              field={@form[:search]}
              type="select"
              label={gettext("Find a courier")}
              options={searches()}
              disabled={not @can_edit}
            />
          </div>
        </.form_section>
      </.form>
    </div>
    """
  end
end
