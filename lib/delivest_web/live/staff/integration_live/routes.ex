defmodule DelivestWeb.Staff.IntegrationLive.Routes do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Integrations.{Channels, Crm, StaffAccess}
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Oms.{OrderSource, SourceStats}
  alias DelivestWeb.Staff.IntegrationLive.{Presentation, StateComponents}

  on_mount {DelivestWeb.Hooks.Permission, "integrations.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id

    context = Presentation.context(branch_id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Order routes"),
       can_edit: Identity.can?(socket.assigns.current_staff, "integrations.update"),
       stats: SourceStats.today(branch_id),
       context: context
     )
     |> assign_crm(context.crm)}
  end

  @impl true
  def handle_event("toggle", %{"source" => source}, socket) do
    sources = toggle(socket.assigns.crm.sources || [], source)

    with true <- StaffAccess.allowed?(socket.assigns.provider),
         {:ok, crm} <-
           Crm.update_branch_settings(
             socket.assigns.current_staff,
             socket.assigns.current_branch.id,
             %{"sources" => sources}
           ) do
      {:noreply, assign_crm(socket, crm)}
    else
      reason when reason in [false, {:error, :forbidden}] ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to save"))}
    end
  end

  defp toggle(sources, source) do
    if source in sources, do: List.delete(sources, source), else: sources ++ [source]
  end

  defp assign_crm(socket, crm) do
    provider = BranchSettings.active_provider(crm)
    provider = if StaffAccess.allowed?(provider), do: provider
    context = %{socket.assigns.context | crm: crm}
    state = provider && Presentation.state(provider, context)

    assign(socket,
      context: context,
      crm: crm,
      provider: provider,
      provider_name: provider && Crm.provider_name(provider),
      state: state
    )
  end

  defp source_label("app"), do: gettext("App")
  defp source_label("staff"), do: gettext("Admin")
  defp source_label("pos"), do: gettext("POS")
  defp source_label(source), do: Channels.name(source)

  defp source_icon("app"), do: "hero-device-phone-mobile"
  defp source_icon("staff"), do: "hero-computer-desktop"
  defp source_icon(_source), do: "hero-shopping-bag"

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/integrations"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={gettext("Where orders come from and which of them go further to the CRM.")}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <DelivestWeb.GatewayNote.gateway_summary branch={@current_branch} />

      <div :if={is_nil(@provider)} id="routes-no-crm" class="staff-alert">
        <.icon name="hero-information-circle" class="size-5" />
        <span>{gettext("No CRM is connected to this branch. All orders stay in the app.")}</span>
      </div>

      <StateComponents.summary
        :if={@state}
        id="routes-state"
        state={@state}
        can_recover={Identity.can?(@current_staff, "orders.update")}
        branch={@current_branch}
      />

      <.table
        id="order-route-rules"
        rows={OrderSource.all()}
        row_id={&"route-source-#{&1}"}
      >
        <:col :let={source} label={gettext("Source")}>
          <span class="inline-flex items-center gap-2 font-medium">
            <.icon name={source_icon(source)} class="size-4 text-base-content/70" />
            {source_label(source)}
          </span>
        </:col>
        <:col label={gettext("Destination")}>
          <span>{@provider_name || gettext("No CRM")}</span>
        </:col>
        <:col :let={source} label={gettext("Orders")}>
          <% stats = Map.get(@stats, source, %{orders: 0, failed: 0}) %>
          <span class="tabular-nums">{gettext("Today: %{count}", count: stats.orders)}</span>
          <span :if={stats.failed > 0} class="text-error">
            · {gettext("errors: %{count}", count: stats.failed)}
          </span>
        </:col>
        <:col :let={source} label={gettext("Status")}>
          <% active? = not is_nil(@provider) and source in (@crm.sources || []) %>
          <button
            id={"route-toggle-#{source}"}
            type="button"
            role="switch"
            aria-label={source_label(source)}
            aria-checked={to_string(active?)}
            data-slot="switch"
            disabled={not @can_edit or is_nil(@provider)}
            phx-click="toggle"
            phx-value-source={source}
          >
            <span data-slot="switch-thumb" />
          </button>
        </:col>
      </.table>
    </div>
    """
  end
end
