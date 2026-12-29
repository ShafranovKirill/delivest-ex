defmodule DelivestWeb.Staff.IntegrationLive.JournalComponent do
  use DelivestWeb, :live_component

  alias Delivest.Integrations.Journal
  alias Delivest.Integrations.Journal.Request
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  @impl true
  def mount(socket), do: {:ok, assign(socket, failed: false)}

  @impl true
  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> load()}
  end

  @impl true
  def handle_event("refresh", _params, socket), do: {:noreply, load(socket)}

  def handle_event("failed", _params, socket),
    do: {:noreply, socket |> assign(failed: not socket.assigns.failed) |> load()}

  defp load(socket) do
    %{provider: provider, branch_id: branch_id, failed: failed} = socket.assigns

    requests =
      provider |> Journal.list(branch_id, failed: failed) |> Enum.map(&Journal.for_display/1)

    assign(socket, requests: requests)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} data-slot="card" class="staff-card bg-base-100 border border-base-300">
      <div class="staff-card-body gap-4">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 class="staff-card-title text-base">{gettext("Request journal")}</h2>
            <p class="text-sm text-base-content/60">
              {gettext("The last requests to and from the service. Secrets are hidden.")}
            </p>
          </div>
          <div class="flex items-center gap-2">
            <label class="staff-field-label cursor-pointer gap-2 text-sm">
              <input
                type="checkbox"
                class="staff-switch staff-switch-sm"
                role="switch"
                checked={@failed}
                phx-click="failed"
                phx-target={@myself}
              />
              {gettext("Errors only")}
            </label>
            <.button
              variant="outline"
              type="button"
              class="staff-button-sm"
              phx-click="refresh"
              phx-target={@myself}
              title={gettext("Refresh")}
              aria-label={gettext("Refresh")}
            >
              <.icon name="hero-arrow-path" class="size-4" />
            </.button>
          </div>
        </div>

        <.table id={"#{@id}-rows"} rows={@requests} empty_title={gettext("No requests yet.")}>
          <:col :let={request} label={gettext("Status")}>
            <span class={[
              "staff-badge staff-badge-sm tabular-nums",
              if(Request.failed?(request), do: "staff-badge-error", else: "staff-badge-ghost")
            ]}>
              {request.status || gettext("no response")}
            </span>
          </:col>
          <:col :let={request} label={gettext("Request")}>
            <details id={"journal-#{request.id}"} data-slot="collapsible" class="group min-w-0">
              <summary class="cursor-pointer break-all font-mono text-xs">
                <span class="sr-only">
                  {if request.direction == :in, do: gettext("Incoming"), else: gettext("Outgoing")}
                </span>
                <.icon
                  name={
                    if request.direction == :in,
                      do: "hero-arrow-down-left",
                      else: "hero-arrow-up-right"
                  }
                  class="size-4 align-middle text-base-content/60"
                />
                {request.method} {request.url}
              </summary>
              <div class="mt-2 space-y-2 text-xs">
                <p :if={request.error} class="text-error">{request.error}</p>
                <.body :if={request.request} title={gettext("Request")} body={request.request} />
                <.body :if={request.response} title={gettext("Response")} body={request.response} />
              </div>
            </details>
          </:col>
          <:col :let={request} label={gettext("Duration")} numeric>
            {if request.duration_ms,
              do: gettext("%{duration} ms", duration: request.duration_ms),
              else: "—"}
          </:col>
          <:col :let={request} label={gettext("Date")}>
            <span class="whitespace-nowrap">{OrderHelpers.local_datetime(request.inserted_at)}</span>
          </:col>
        </.table>
      </div>
    </section>
    """
  end

  attr :title, :string, required: true
  attr :body, :string, required: true

  defp body(assigns) do
    ~H"""
    <div>
      <div class="mb-1 font-semibold text-base-content/70">{@title}</div>
      <pre class="max-h-64 overflow-auto whitespace-pre-wrap break-all rounded bg-base-200 p-2">{@body}</pre>
    </div>
    """
  end
end
