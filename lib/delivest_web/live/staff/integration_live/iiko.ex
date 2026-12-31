defmodule DelivestWeb.Staff.IntegrationLive.Iiko do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Integrations.{Crm, Iiko}
  alias Delivest.Integrations.Crm.{BranchSettings, StopSync}
  alias DelivestWeb.Staff.IntegrationLive.{HealthComponent, JournalComponent, Presentation}

  on_mount {DelivestWeb.Hooks.Permission, "integrations.read"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "iiko",
       can_edit: Identity.can?(socket.assigns.current_staff, "integrations.update"),
       tab: :settings,
       organizations: [],
       terminal_groups: [],
       payment_types: []
     )
     |> assign_settings(Crm.get_branch_settings(socket.assigns.current_branch.id))
     |> assign_context()}
  end

  @impl true
  def handle_event("tab", %{"tab" => tab}, socket) when tab in ~w(settings menu journal),
    do: {:noreply, assign(socket, tab: String.to_existing_atom(tab))}

  def handle_event("validate", %{"crm" => params}, socket) do
    changeset =
      socket.assigns.crm
      |> Crm.change_branch_settings(settings_params(params, socket.assigns))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "crm"))}
  end

  def handle_event("save", %{"crm" => params}, socket) do
    case Crm.update_branch_settings(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id,
           settings_params(params, socket.assigns)
         ) do
      {:ok, crm} ->
        {:noreply,
         socket
         |> assign_settings(crm)
         |> assign_context()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "iiko-settings"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(Map.put(changeset, :action, :update), as: "crm"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Please check the highlighted fields"))}
    end
  end

  def handle_event("load", _params, socket) do
    with {:ok, %{organizations: organizations, terminal_groups: groups, payment_types: types}} <-
           Iiko.load_settings(socket.assigns.current_staff, socket.assigns.current_branch.id) do
      {:noreply,
       assign(socket, organizations: organizations, terminal_groups: groups, payment_types: types)}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
    end
  end

  def handle_event("webhooks", _params, socket) do
    case Iiko.register_webhooks(socket.assigns.current_staff, socket.assigns.current_branch.id) do
      {:ok, _body} -> {:noreply, put_flash(socket, :info, gettext("iiko will send updates"))}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
    end
  end

  def handle_event("sync_stops", _params, socket) do
    case StopSync.sync(socket.assigns.current_staff, socket.assigns.current_branch.id) do
      {:ok, _result} -> {:noreply, put_flash(socket, :info, gettext("Stop list updated"))}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
    end
  end

  defp assign_settings(socket, crm) do
    active_provider = BranchSettings.active_provider(crm)
    crm = %{crm | enabled: active_provider == :iiko, iiko: crm.iiko || %Iiko.Settings{}}

    assign(socket,
      crm: crm,
      active_provider: active_provider,
      form: to_form(Crm.change_branch_settings(crm), as: "crm")
    )
  end

  defp assign_context(socket) do
    assign(socket, context: Presentation.context(socket.assigns.current_branch.id))
  end

  defp settings_params(params, assigns) do
    provider = "iiko"
    submitted? = params["enabled"] in [true, "true"]
    displayed? = assigns.crm.enabled == true

    cond do
      submitted? and not displayed? ->
        params |> Map.put("enabled", "true") |> Map.put("provider", provider)

      submitted? ->
        Map.put(params, "provider", provider)

      displayed? ->
        Map.delete(params, "provider")

      true ->
        params |> Map.delete("provider") |> Map.delete("enabled")
    end
  end

  defp api_key?(%BranchSettings{iiko: %{api_key: key}}), do: key not in [nil, ""]
  defp api_key?(_crm), do: false

  defp ready?(%BranchSettings{iiko: settings}), do: Iiko.configured?(settings)

  defp options(list, current) do
    list = Enum.map(list, &{&1.name, &1.id})

    if current in [nil, ""] or Enum.any?(list, &(elem(&1, 1) == current)),
      do: list,
      else: [{current, current} | list]
  end

  defp error_text({:iiko, _status, text}), do: gettext("iiko error: %{error}", error: text)
  defp error_text({:iiko, text}), do: gettext("iiko error: %{error}", error: text)
  defp error_text(:forbidden), do: gettext("Permission denied")
  defp error_text(_reason), do: gettext("iiko did not respond, try again later")

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/integrations"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={gettext("Orders go to the restaurant POS, statuses and the stop list come back.")}
    >
      <:actions :if={@can_edit and @tab == :settings}>
        <.button variant="primary" type="submit" form="iiko-settings">{gettext("Save")}</.button>
      </:actions>
    </.page_header>
    """
  end

  def staff_page_navigation(assigns) do
    ~H"""
    <DelivestWeb.Staff.SubsectionNavigation.integration_tabs active={@tab}>
      <:tab value={:settings}>{gettext("Settings")}</:tab>
      <:tab value={:menu}>{gettext("Menu")}</:tab>
      <:tab value={:journal}>{gettext("Request journal")}</:tab>
    </DelivestWeb.Staff.SubsectionNavigation.integration_tabs>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.live_component
        :if={@tab == :settings}
        module={HealthComponent}
        id="iiko-health"
        provider={:iiko}
        branch_id={@current_branch.id}
        staff={@current_staff}
        context={@context}
      />

      <.form
        :if={@tab == :settings}
        for={@form}
        id="iiko-settings"
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <fieldset disabled={!@can_edit} class="space-y-4">
          <.input
            field={@form[:enabled]}
            type="checkbox"
            role="switch"
            class="staff-switch"
            label={gettext("Send orders to iiko")}
          />
          <p
            :if={@active_provider && @active_provider != :iiko}
            id="iiko-provider-switch"
            class="text-xs text-warning"
          >
            {gettext(
              "Orders are now sent to %{crm}. Turning this on will switch sending to iiko.",
              crm: Crm.provider_name(@active_provider)
            )}
          </p>

          <.input
            field={@form[:menu_source]}
            type="select"
            label={gettext("Menu source")}
            options={[{gettext("Ours, the CRM is only checked"), "own"}, {"iiko", "crm"}]}
          />

          <.inputs_for :let={iiko} field={@form[:iiko]}>
            <.input
              field={iiko[:api_key]}
              type="password"
              value=""
              autocomplete="new-password"
              placeholder={if api_key?(@crm), do: gettext("Saved, enter a new one to replace it")}
              label={gettext("iiko API key")}
            />
            <p class="-mt-2 text-xs text-base-content/60">
              {gettext("iikoWeb → Integrations → API keys. Save the key, then load the lists.")}
            </p>

            <.button
              :if={api_key?(@crm)}
              variant="outline"
              id="iiko-load"
              type="button"
              phx-click="load"
              phx-disable-with={gettext("Loading...")}
              class="staff-button-sm"
            >
              <.icon name="hero-arrow-path" class="size-4" /> {gettext("Load from iiko")}
            </.button>

            <div class="grid gap-4 sm:grid-cols-2">
              <.input
                field={iiko[:organization_id]}
                type="select"
                prompt={gettext("Choose")}
                label={gettext("Organization")}
                options={options(@organizations, iiko[:organization_id].value)}
              />
              <.input
                field={iiko[:terminal_group_id]}
                type="select"
                prompt={gettext("Choose")}
                label={gettext("Terminal group")}
                options={options(@terminal_groups, iiko[:terminal_group_id].value)}
              />
            </div>

            <p class="text-sm font-medium">{gettext("Payment types in iiko")}</p>
            <div class="grid gap-4 sm:grid-cols-3">
              <.input
                field={iiko[:cash_payment_type_id]}
                type="select"
                prompt={gettext("Choose")}
                label={gettext("Cash")}
                options={options(@payment_types, iiko[:cash_payment_type_id].value)}
              />
              <.input
                field={iiko[:card_payment_type_id]}
                type="select"
                prompt={gettext("Choose")}
                label={gettext("Card")}
                options={options(@payment_types, iiko[:card_payment_type_id].value)}
              />
              <.input
                field={iiko[:online_payment_type_id]}
                type="select"
                prompt={gettext("Choose")}
                label={gettext("Online")}
                options={options(@payment_types, iiko[:online_payment_type_id].value)}
              />
            </div>

            <.input
              field={iiko[:sync_stops]}
              type="checkbox"
              label={gettext("Take the stop list from iiko")}
            />
          </.inputs_for>

          <div class="flex flex-wrap gap-2">
            <.button
              :if={ready?(@crm)}
              variant="outline"
              id="iiko-webhooks"
              type="button"
              phx-click="webhooks"
            >
              {gettext("Connect iiko updates")}
            </.button>
            <.button
              :if={ready?(@crm) and @crm.iiko.sync_stops}
              variant="outline"
              type="button"
              phx-click="sync_stops"
            >
              {gettext("Update the stop list")}
            </.button>
          </div>
        </fieldset>
      </.form>

      <.live_component
        :if={@tab == :menu}
        module={DelivestWeb.Staff.IntegrationLive.MenuImportComponent}
        id="iiko-menu"
        branch_id={@current_branch.id}
        staff={@current_staff}
        can_edit={@can_edit}
      />

      <.live_component
        :if={@tab == :journal}
        module={JournalComponent}
        id="iiko-journal"
        provider={:iiko}
        branch_id={@current_branch.id}
      />
    </div>
    """
  end
end
