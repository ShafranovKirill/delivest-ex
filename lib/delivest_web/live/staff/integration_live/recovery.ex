defmodule DelivestWeb.Staff.IntegrationLive.Recovery do
  use DelivestWeb, :live_view

  alias Delivest.{Events, Identity}
  alias Delivest.Integrations.Crm

  on_mount {DelivestWeb.Hooks.Permission, "orders.update"}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> stream_configure(:events, dom_id: &"event-#{&1.event_id}-#{&1.subscriber}")
      |> stream_configure(:commands, dom_id: &"command-#{&1.job_id}")
      |> stream_configure(:syncs, dom_id: &"sync-#{&1.id}")
      |> assign(page_title: gettext("Delivery recovery"), pending: nil)
      |> refresh()

    {:ok, socket}
  end

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, refresh(socket)}

  def handle_event("choose", %{"kind" => kind, "id" => id, "action" => action} = params, socket)
      when kind in ["event", "command"] and action in ["done", "retry"] do
    subscriber = params["subscriber"]

    trigger =
      case kind do
        "event" -> "event-#{action}-event-#{id}-#{subscriber}"
        "command" -> "command-#{action}-command-#{id}"
      end

    pending = %{kind: kind, id: id, action: action, subscriber: subscriber, trigger: trigger}
    {:noreply, assign(socket, pending: pending)}
  end

  def handle_event("confirm", _, %{assigns: %{pending: nil}} = socket), do: {:noreply, socket}

  def handle_event("confirm", _, socket) do
    %{kind: kind, id: id, action: action, subscriber: subscriber} = socket.assigns.pending
    staff = socket.assigns.current_staff
    branch_id = socket.assigns.current_branch.id

    result =
      case kind do
        "event" ->
          Events.resolve_delivery(staff, branch_id, id, subscriber, action)

        "command" ->
          case Integer.parse(id) do
            {job_id, ""} -> Crm.resolve_command(staff, branch_id, job_id, action)
            _ -> {:error, :invalid_job_id}
          end
      end

    socket =
      case result do
        {:ok, _} ->
          socket
          |> assign(pending: nil)
          |> refresh()
          |> put_flash(:info, gettext("Resolution saved"))

        {:error, _} ->
          socket
          |> assign(pending: nil)
          |> refresh()
          |> put_flash(:error, gettext("Resolution failed"))
      end

    {:noreply, socket}
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, pending: nil)}

  defp refresh(socket) do
    staff = socket.assigns.current_staff
    branch_id = socket.assigns.current_branch.id

    case {Events.list_blocked(staff, branch_id), Crm.list_unknown_commands(staff, branch_id),
          Crm.list_unknown_syncs(staff, branch_id)} do
      {{:ok, events}, {:ok, commands}, {:ok, syncs}} ->
        socket
        |> stream(:events, events, reset: true)
        |> stream(:commands, commands, reset: true)
        |> stream(:syncs, syncs, reset: true)
        |> assign(
          empty_recovery: %{events: events == [], commands: commands == [], syncs: syncs == []}
        )

      _ ->
        socket
        |> stream(:events, [], reset: true)
        |> stream(:commands, [], reset: true)
        |> stream(:syncs, [], reset: true)
        |> assign(empty_recovery: %{events: true, commands: true, syncs: true})
        |> put_flash(:error, gettext("Permission denied"))
    end
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      back={~p"/staff/b/#{@current_branch}/integrations"}
      title={gettext("Delivery recovery")}
      subtitle={gettext("Compare the provider record before confirming or retrying a delivery.")}
    >
      <:actions>
        <.button id="recovery-refresh" type="button" phx-click="refresh">{gettext("Refresh")}</.button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <section aria-labelledby="recovery-events-title" class="space-y-3">
        <h2 id="recovery-events-title" class="text-lg font-semibold">
          {gettext("Blocked event deliveries")}
        </h2>
        <.table id="recovery-events" rows={@streams.events}>
          <:col :let={{_, delivery}} label={gettext("Event")}>
            <span class="break-all font-mono text-xs">{delivery.event_id}</span>
          </:col>
          <:col :let={{_, delivery}} label={gettext("Subscriber")}>{delivery.subscriber}</:col>
          <:col :let={{_, delivery}} label={gettext("Order")}>
            <.link
              :if={Identity.can?(@current_staff, "orders.read")}
              navigate={~p"/staff/b/#{@current_branch}/orders/#{delivery.aggregate_id}"}
              class="break-all font-mono text-xs"
            >{delivery.aggregate_id}</.link>
            <span
              :if={!Identity.can?(@current_staff, "orders.read")}
              class="break-all font-mono text-xs"
            >
              {delivery.aggregate_id}
            </span>
          </:col>
          <:action :let={{dom_id, delivery}}>
            <.recovery_actions
              dom_id={dom_id}
              kind="event"
              record_id={delivery.event_id}
              subscriber={delivery.subscriber}
              done_label={gettext("Execution confirmed")}
            />
          </:action>
        </.table>
        <.empty_state :if={@empty_recovery.events} title={gettext("No blocked deliveries")} />
      </section>

      <section aria-labelledby="recovery-syncs-title" class="space-y-3">
        <h2 id="recovery-syncs-title" class="text-lg font-semibold">
          {gettext("CRM orders needing review")}
        </h2>
        <.table id="recovery-syncs" rows={@streams.syncs}>
          <:col :let={{_, order}} label={gettext("Order")}>
            <span class="break-all font-mono text-xs">{order.number} · {order.id}</span>
          </:col>
          <:action :let={{_, order}}>
            <.button
              id={"sync-open-#{order.id}"}
              navigate={~p"/staff/b/#{@current_branch}/orders/#{order.id}"}
            >
              {gettext("Open order resolution")}
            </.button>
          </:action>
        </.table>
        <.empty_state :if={@empty_recovery.syncs} title={gettext("No orders needing review")} />
      </section>

      <section aria-labelledby="recovery-commands-title" class="space-y-3">
        <h2 id="recovery-commands-title" class="text-lg font-semibold">
          {gettext("CRM commands needing review")}
        </h2>
        <.table id="recovery-commands" rows={@streams.commands}>
          <:col :let={{_, command}} label={gettext("Command")}>{command.job_id}</:col>
          <:col :let={{_, command}} label={gettext("Order")}>
            <span class="break-all font-mono text-xs">{command.order_id}</span>
          </:col>
          <:col :let={{_, command}} label={gettext("Status")}>{command.phase}</:col>
          <:action :let={{dom_id, command}}>
            <.recovery_actions
              dom_id={dom_id}
              kind="command"
              record_id={command.job_id}
              done_label={gettext("Confirmed at provider")}
            />
          </:action>
        </.table>
        <.empty_state :if={@empty_recovery.commands} title={gettext("No commands needing review")} />
      </section>

      <dialog
        :if={@pending}
        id="recovery-confirm"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="recovery-confirm-title"
        class="staff-dialog"
        phx-hook="FoundationDialog"
        phx-mounted={JS.ignore_attributes("open")}
        phx-remove={JS.focus(to: ~s([id="#{@pending.trigger}"]))}
      >
        <div
          id="recovery-confirm-panel"
          class="w-full max-w-lg space-y-3 rounded-lg border border-base-300 bg-base-100 p-6 shadow-lg"
        >
          <p id="recovery-confirm-title" class="font-semibold">
            {gettext("Verify this exact delivery before proceeding.")}
          </p>

          <span class="font-mono text-xs break-all">
            {@pending.kind}: {@pending.id} {if @pending.subscriber, do: "· #{@pending.subscriber}"}
          </span>
          <span>
            {if @pending.action == "done",
              do: gettext("Mark execution confirmed"),
              else: gettext("Retry after checking")}
          </span>
          <button
            id="recovery-confirm-button"
            type="button"
            phx-click="confirm"
            class="staff-button staff-button-primary staff-button-sm"
          >
            {if @pending.action == "done",
              do: gettext("Confirm execution"),
              else: gettext("Confirm retry")}
          </button>
          <button
            autofocus
            data-dialog-dismiss
            id="recovery-cancel-button"
            type="button"
            phx-click="cancel"
            class="staff-button staff-button-ghost staff-button-sm"
          >
            {gettext("Cancel")}
          </button>
        </div>
      </dialog>
    </div>
    """
  end

  attr :dom_id, :string, required: true
  attr :kind, :string, required: true
  attr :record_id, :any, required: true
  attr :subscriber, :string, default: nil
  attr :done_label, :string, required: true

  defp recovery_actions(assigns) do
    ~H"""
    <div class="flex flex-wrap justify-end gap-2">
      <.button
        :for={{action, label} <- [{"retry", gettext("Retry after checking")}, {"done", @done_label}]}
        id={"#{@kind}-#{action}-#{@dom_id}"}
        type="button"
        class="staff-button staff-button-outline staff-button-sm"
        phx-click="choose"
        phx-value-kind={@kind}
        phx-value-id={@record_id}
        phx-value-subscriber={@subscriber}
        phx-value-action={action}
      >{label}</.button>
    </div>
    """
  end
end
