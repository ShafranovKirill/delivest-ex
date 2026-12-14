defmodule DelivestWeb.Staff.DiagnosticsLive.Index do
  use DelivestWeb, :live_view

  alias DelivestWeb.Staff.DataSystemNavigation

  on_mount {DelivestWeb.Hooks.Permission, "logs.read"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: gettext("Metrics"))}
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header compact={assigns[:compact_settings_header] || false} title={gettext("Metrics")} />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <DataSystemNavigation.tabs active={:metrics} staff={@current_staff} />
    <.button
      href={~p"/staff/metrics"}
      target="_blank"
      rel="noopener"
      class="staff-button staff-button-outline my-4"
    >
      {gettext("Open metrics")}
    </.button>
    <iframe
      id="staff-metrics-frame"
      title={gettext("Metrics")}
      src={~p"/staff/metrics"}
      class="h-[calc(100dvh-var(--staff-header-height)-3rem)] min-h-96 w-full rounded-box border border-base-300 bg-base-100"
    />
    """
  end
end
