defmodule DelivestWeb.Staff.IntegrationLive.Recovery do
  use DelivestWeb, :live_view

  alias Delivest.{Events, Identity}
  alias Delivest.Integrations.Crm

  on_mount {DelivestWeb.Hooks.Permission, "orders.update"}

  @sections %{"events" => :events, "commands" => :commands, "syncs" => :syncs}
  @first_page %{stack: [{nil, []}], next: nil, seen: [], empty?: true}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> stream_configure(:events, dom_id: &"event-#{&1.event_id}-#{&1.subscriber}")
      |> stream_configure(:commands, dom_id: &"command-#{&1.job_id}")
      |> stream_configure(:syncs, dom_id: &"sync-#{&1.id}")
      |> assign(
        page_title: gettext("Delivery recovery"),
        pending: nil,
        pages: first_pages(),
        command_review?: false,
        recovery_staff: nil
      )
      |> refresh()

    {:ok, socket}
  end

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, refresh(socket)}

  def handle_event("recovery-page", %{"section" => section, "direction" => direction}, socket) do
    with {:ok, kind} <- Map.fetch(@sections, section),
         {:ok, stack} <- page_stack(socket.assigns.pages[kind], direction) do
      socket =
        socket
        |> update(:pages, &put_in(&1[kind].stack, stack))
        |> load_pages([kind])

      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("choose", %{"kind" => kind, "id" => id, "action" => action} = params, socket)
      when kind in ["event", "command"] and action in ["done", "retry"] do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    branch_id = socket.assigns.current_branch.id

    if Identity.authorize(staff, "orders.update", branch_id) == :ok and
         (kind == "event" or Crm.command_review_allowed?(staff)) do
      subscriber = params["subscriber"]

      trigger =
        case kind do
          "event" -> "event-#{action}-event-#{id}-#{subscriber}"
          "command" -> "command-#{action}-command-#{id}"
        end

      pending = %{kind: kind, id: id, action: action, subscriber: subscriber, trigger: trigger}
      {:noreply, assign(socket, pending: pending)}
    else
      {:noreply, denial(socket, kind)}
    end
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

        {:error, :forbidden} ->
          denial(socket, kind)

        {:error, _} ->
          socket
          |> assign(pending: nil)
          |> load_pages(Map.values(@sections))
          |> put_flash(:error, gettext("Resolution failed"))
      end

    {:noreply, socket}
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, pending: nil)}

  @impl true
  def handle_info(event, socket) when event in [:role_updated, :staff_updated] do
    socket = load_pages(socket, Map.values(@sections))

    socket =
      if match?(%{kind: "command"}, socket.assigns.pending) and not socket.assigns.command_review? do
        socket
        |> assign(pending: nil)
        |> put_flash(:error, administrator_required())
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp first_pages, do: Map.new(Map.values(@sections), &{&1, @first_page})

  defp refresh(socket), do: load_pages(socket, Map.values(@sections), reconcile: true)

  defp page_stack(%{next: next, stack: stack, seen: seen}, "next") when not is_nil(next),
    do: {:ok, [{next, seen} | stack]}

  defp page_stack(%{stack: [_ | [_ | _] = previous]}, "previous"), do: {:ok, previous}
  defp page_stack(_page, _direction), do: :error

  defp denial(socket, kind) do
    message =
      if kind == "command", do: administrator_required(), else: gettext("Permission denied")

    socket
    |> assign(pending: nil)
    |> load_pages(Map.values(@sections))
    |> put_flash(:error, message)
  end

  defp administrator_required,
    do: gettext("Administrator permission is required for CRM commands")

  defp load_pages(socket, kinds, opts \\ []) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    branch_id = socket.assigns.current_branch.id

    case Identity.authorize(staff, "orders.update", branch_id) do
      :ok ->
        allowed? = Crm.command_review_allowed?(staff)

        kinds =
          if allowed? == socket.assigns.command_review?,
            do: kinds,
            else: Enum.uniq([:commands | kinds])

        socket
        |> assign(command_review?: allowed?, recovery_staff: staff)
        |> load_authorized_pages(kinds, staff, branch_id, opts)

      {:error, :forbidden} ->
        socket
        |> assign(pages: first_pages(), command_review?: false, recovery_staff: nil, pending: nil)
        |> stream(:events, [], reset: true)
        |> stream(:commands, [], reset: true)
        |> stream(:syncs, [], reset: true)
        |> put_flash(:error, gettext("Permission denied"))
    end
  end

  defp load_authorized_pages(socket, kinds, staff, branch_id, opts) do
    Enum.reduce(kinds, socket, fn kind, acc ->
      page = acc.assigns.pages[kind]
      [{cursor, _} | _] = page.stack
      {:ok, result} = read_page(kind, staff, branch_id, cursor, page.stack, opts)

      # Pending syncs can get a new updated_at while remaining on the recovery list.
      # Keep earlier pages' IDs so these rows do not appear again while going forward.
      seen = if kind == :syncs, do: Enum.map(result.entries, & &1.id), else: []
      updated = %{page | next: result.next_cursor, empty?: result.entries == [], seen: seen}

      acc
      |> stream(kind, result.entries, reset: true)
      |> update(:pages, &Map.put(&1, kind, updated))
    end)
  end

  defp read_page(:events, staff, branch_id, cursor, _stack, opts),
    do: Events.blocked_page(staff, branch_id, cursor, opts)

  defp read_page(:commands, staff, branch_id, cursor, _stack, opts),
    do: Crm.unknown_commands_page(staff, branch_id, cursor, opts)

  defp read_page(:syncs, staff, branch_id, cursor, stack, opts) do
    seen = Enum.flat_map(stack, &elem(&1, 1))
    Crm.unknown_syncs_page(staff, branch_id, cursor, Keyword.put(opts, :seen, seen))
  end

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/integrations"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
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
              :if={Identity.can?(@recovery_staff, "orders.read")}
              navigate={~p"/staff/b/#{@current_branch}/orders/#{delivery.aggregate_id}"}
              class="break-all font-mono text-xs"
            >{delivery.aggregate_id}</.link>
            <span
              :if={!Identity.can?(@recovery_staff, "orders.read")}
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
        <.empty_state :if={@pages.events.empty?} title={gettext("No blocked deliveries")} />
        <.page_buttons section="events" page={@pages.events} />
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
        <.empty_state :if={@pages.syncs.empty?} title={gettext("No orders needing review")} />
        <.page_buttons section="syncs" page={@pages.syncs} />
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
              :if={@command_review?}
              dom_id={dom_id}
              kind="command"
              record_id={command.job_id}
              done_label={gettext("Confirmed at provider")}
            />
            <span :if={!@command_review?} data-role="command-escalation" class="text-sm">
              {gettext("Ask an administrator to confirm this CRM command")}
            </span>
          </:action>
        </.table>
        <.empty_state :if={@pages.commands.empty?} title={gettext("No commands needing review")} />
        <.page_buttons section="commands" page={@pages.commands} />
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
          <.button
            variant="primary"
            id="recovery-confirm-button"
            type="button"
            phx-click="confirm"
            class="staff-button-sm"
          >
            {if @pending.action == "done",
              do: gettext("Confirm execution"),
              else: gettext("Confirm retry")}
          </.button>
          <.button
            variant="outline"
            autofocus
            data-dialog-dismiss
            id="recovery-cancel-button"
            type="button"
            phx-click="cancel"
            class="staff-button-sm"
          >
            {gettext("Cancel")}
          </.button>
        </div>
      </dialog>
    </div>
    """
  end

  attr :section, :string, required: true
  attr :page, :map, required: true

  defp page_buttons(assigns) do
    ~H"""
    <div
      :if={@page.next || length(@page.stack) > 1}
      role="group"
      aria-labelledby={"recovery-#{@section}-title"}
      class="flex flex-wrap gap-2"
    >
      <.button
        :if={length(@page.stack) > 1}
        id={"recovery-#{@section}-previous"}
        type="button"
        phx-click="recovery-page"
        phx-value-section={@section}
        phx-value-direction="previous"
      >{gettext("Previous")}</.button>
      <.button
        :if={@page.next}
        id={"recovery-#{@section}-next"}
        type="button"
        phx-click="recovery-page"
        phx-value-section={@section}
        phx-value-direction="next"
      >{gettext("Next")}</.button>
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
        variant="outline"
        id={"#{@kind}-#{action}-#{@dom_id}"}
        type="button"
        class="staff-button-sm"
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
