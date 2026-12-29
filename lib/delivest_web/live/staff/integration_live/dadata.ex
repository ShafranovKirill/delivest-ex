defmodule DelivestWeb.Staff.IntegrationLive.Dadata do
  use DelivestWeb, :live_view

  alias Delivest.Integrations.Dadata
  alias Delivest.Identity
  alias DelivestWeb.Staff.IntegrationLive.{HealthComponent, Presentation}
  import DelivestWeb.Staff.FoundationComponents, only: [form_section: 1, setting_row: 1]

  on_mount {DelivestWeb.Hooks.Permission, "admin"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Delivery address on the map"),
       selectable_branches:
         Identity.list_branch_for_staff(socket.assigns.current_staff, preload: :info)
     )
     |> assign_settings(Dadata.get_settings())
     |> assign_context()}
  end

  @impl true
  def handle_event("validate", %{"dadata" => params}, socket) do
    changeset =
      socket.assigns.settings
      |> Dadata.change_settings(omit_blank_key(params))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "dadata"))}
  end

  def handle_event("save", %{"dadata" => params}, socket) do
    case Dadata.update_settings(socket.assigns.current_staff, omit_blank_key(params)) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign_settings(settings)
         |> assign_context()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "dadata-settings"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "dadata"))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  defp omit_blank_key(%{"api_key" => ""} = params), do: Map.delete(params, "api_key")
  defp omit_blank_key(params), do: params

  defp assign_settings(socket, settings) do
    assign(socket,
      settings: settings,
      form: to_form(Dadata.change_settings(settings), as: "dadata")
    )
  end

  defp assign_context(socket) do
    assign(socket, context: Presentation.context(nil))
  end

  @impl true
  def handle_params(params, _url, socket) do
    branch = Enum.find(socket.assigns.selectable_branches, &(&1.slug == params["return_branch"]))
    {:noreply, assign(socket, :return_path, branch && ~p"/staff/b/#{branch}/delivery/address")}
  end

  def staff_back_item(assigns) do
    path =
      assigns.return_path ||
        if(
          assigns[:current_branch] &&
            String.starts_with?(assigns[:current_path] || "", "/staff/b/"),
          do: ~p"/staff/b/#{assigns.current_branch}/integrations",
          else: ~p"/staff/integrations"
        )

    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={
        gettext(
          "Customers pick the address on the map with dadata.ru suggestions. When it is off, the address is typed into plain fields. The settings are shared by every branch."
        )
      }
    >
      <:actions>
        <.button
          variant="primary"
          type="submit"
          form="dadata-settings"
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
      <.live_component
        module={HealthComponent}
        id="dadata-health"
        provider={:dadata}
        branch_id={nil}
        staff={@current_staff}
        context={@context}
      />

      <.form
        for={@form}
        id="dadata-settings"
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <.form_section
          id="dadata-connection"
          title={gettext("Connection")}
          description={gettext("The settings are shared by every branch.")}
          layout="settings"
        >
          <.setting_row id="dadata-api-key" label={gettext("API key")} control_id="dadata_api_key">
            <:control :let={described_by}>
              <.input
                field={@form[:api_key]}
                type="password"
                value=""
                autocomplete="new-password"
                aria-describedby={described_by}
                placeholder={
                  if @settings.api_key not in [nil, ""],
                    do: gettext("Saved, enter a new one to replace it")
                }
              />
            </:control>
          </.setting_row>
          <.setting_row
            id="dadata-enabled"
            label={gettext("Enabled")}
            control_id="dadata_enabled"
            variant="switch"
          >
            <:control :let={described_by}>
              <.input
                field={@form[:enabled]}
                type="checkbox"
                role="switch"
                class="staff-switch"
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>
        </.form_section>
      </.form>
      <section :if={@selectable_branches != []} class="space-y-3">
        <h2 class="font-semibold">{gettext("Delivery city")}</h2>
        <.table id="dadata-branches" rows={@selectable_branches}>
          <:col :let={branch} label={gettext("Branch")}>{branch.name}</:col>
          <:col :let={branch} label={gettext("Delivery city")}>
            {(branch.info && branch.info.city) || "—"}
          </:col>
          <:action :let={branch}>
            <.link
              navigate={~p"/staff/branches/#{branch.slug}/edit/location"}
              class="staff-link staff-link-primary"
            >
              {gettext("Delivery city · %{name}", name: branch.name)}
            </.link>
          </:action>
        </.table>
      </section>
    </div>
    """
  end
end
