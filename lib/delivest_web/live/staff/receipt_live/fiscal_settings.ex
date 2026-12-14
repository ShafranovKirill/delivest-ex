defmodule DelivestWeb.Staff.ReceiptLive.FiscalSettings do
  use DelivestWeb, :live_view

  alias Delivest.{Fiscal, Franchise, Identity}
  alias Delivest.Integrations.StaffAccess
  alias DelivestWeb.Staff.Confirmation

  on_mount {DelivestWeb.Hooks.Permission, "franchise.update"}

  @impl true
  def mount(_, _, socket) do
    staff = socket.assigns.current_staff

    branches =
      if Identity.can?(staff, "integrations.read") and StaffAccess.allowed?(:atol),
        do: Identity.list_branch_for_staff(staff, preload: :info),
        else: []

    {:ok,
     assign(socket,
       page_title: gettext("Network fiscal settings"),
       enabled: Fiscal.globally_enabled?(),
       pending: nil,
       fiscal_branches: branches
     )}
  end

  @impl true
  def handle_event("request_toggle", _, socket) do
    current = Fiscal.globally_enabled?()
    {:noreply, assign(socket, enabled: current, pending: !current)}
  end

  def handle_event("cancel_toggle", _, socket), do: {:noreply, assign(socket, pending: nil)}

  def handle_event("confirm_toggle", _, %{assigns: %{pending: enabled}} = socket)
      when is_boolean(enabled) do
    case Franchise.update_settings(Identity.fresh_staff(socket.assigns.current_staff), %{
           "fiscal_enabled" => enabled
         }) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign(enabled: settings.fiscal_enabled, pending: nil)
         |> put_flash(:info, gettext("Settings saved"))}

      {:error, :forbidden} ->
        {:noreply,
         socket |> assign(pending: nil) |> put_flash(:error, gettext("Permission denied"))}

      _ ->
        {:noreply, socket |> assign(pending: nil) |> put_flash(:error, gettext("Failed to save"))}
    end
  end

  def handle_event("confirm_toggle", _, socket), do: {:noreply, socket}

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      title={@page_title}
      back={~p"/staff/franchise"}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.card class="space-y-3 p-4">
        <h2 class="font-semibold">{gettext("Fiscal receipts")}</h2>
        <p>{if @enabled, do: gettext("Enabled"), else: gettext("Disabled")}</p>
        <button
          id="fiscal-toggle"
          type="button"
          phx-click="request_toggle"
          class="staff-button staff-button-outline staff-button-sm"
        >
          {if @enabled, do: gettext("Disable"), else: gettext("Enable")}
        </button>
      </.card>
      <.table :if={@fiscal_branches != []} id="fiscal-branch-providers" rows={@fiscal_branches}>
        <:col :let={branch} label={gettext("Branch")}>
          <.link navigate={~p"/staff/b/#{branch}/integrations/fiscal"} class="staff-link">{branch.name}</.link>
        </:col>
        <:col :let={branch} label={gettext("Status")}>
          {provider_status(branch.info && branch.info.fiscal)}
        </:col>
      </.table>
      <Confirmation.dialog
        :if={is_boolean(@pending)}
        id="fiscal-confirm"
        role="alertdialog"
        title={gettext("Network fiscal settings")}
        message={
          if @pending,
            do: gettext("Enable fiscal receipts for all configured branches?"),
            else: gettext("Disable fiscal receipts for all branches?")
        }
        action={if @pending, do: gettext("Enable"), else: gettext("Disable")}
        cancel={gettext("Cancel")}
        danger={not @pending}
        action_event="confirm_toggle"
        stay_event="cancel_toggle"
        focus_return_id="fiscal-toggle"
      />
    </div>
    """
  end

  defp provider_status(%{mode: :own, enabled: true}), do: gettext("ATOL enabled")
  defp provider_status(%{mode: :own}), do: gettext("ATOL disabled")
  defp provider_status(%{mode: :external}), do: gettext("External system")
  defp provider_status(_), do: gettext("Not configured")
end
