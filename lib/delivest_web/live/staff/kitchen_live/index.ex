defmodule DelivestWeb.Staff.KitchenLive.Index do
  use DelivestWeb, :live_view

  alias Delivest.Oms.Order

  alias Delivest.LocalTime
  alias Delivest.Identity
  alias Delivest.Oms.{Kitchen, Orders}
  alias DelivestWeb.KitchenPresence
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  @tick :timer.seconds(15)
  @highlight :timer.seconds(10)

  @impl true
  def mount(_params, _session, socket) do
    branch = socket.assigns.current_branch
    staff = socket.assigns.current_staff

    if Kitchen.available?(staff, branch.id) do
      socket =
        if connected?(socket) do
          Orders.subscribe(branch.id)
          Kitchen.subscribe(branch.id)
          Kitchen.subscribe_availability(branch.id)
          KitchenPresence.track_screen(self(), branch.id, staff)
          assign(socket, :timer, Process.send_after(self(), :tick, @tick))
        else
          assign(socket, :timer, nil)
        end

      {:ok,
       socket
       |> assign(page_title: gettext("Kitchen"), fresh: MapSet.new(), tickets: [])
       |> load()}
    else
      {:ok, redirect_unavailable(socket)}
    end
  end

  @impl true
  def terminate(_reason, socket) do
    cleanup(socket)
    :ok
  end

  @impl true
  def handle_event("ready", %{"id" => id}, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns
    staff = Identity.fresh_staff(staff)

    case Kitchen.mark_ready(staff, branch.id, id) do
      {:ok, _order} ->
        {:noreply, load(socket)}

      {:error, :kitchen_unavailable} ->
        {:noreply, redirect_unavailable(socket)}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to update the order"))}
    end
  end

  def handle_event("undo", %{"id" => id}, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns
    staff = Identity.fresh_staff(staff)

    case Kitchen.undo_ready(staff, branch.id, id) do
      :ok ->
        {:noreply, load(socket)}

      {:error, :kitchen_unavailable} ->
        {:noreply, redirect_unavailable(socket)}

      {:error, :too_late} ->
        {:noreply, put_flash(socket, :error, gettext("The order is already ready"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  @impl true
  def handle_info({Orders, _event, _order}, socket), do: {:noreply, load(socket)}
  def handle_info({:kitchen_changed, _branch_id}, socket), do: {:noreply, load(socket)}

  def handle_info(:tick, socket) do
    socket = assign(socket, :timer, Process.send_after(self(), :tick, @tick))
    {:noreply, load(socket)}
  end

  def handle_info({:kitchen_availability, branch_id}, socket) do
    if branch_id == socket.assigns.current_branch.id and
         not Kitchen.available?(socket.assigns.current_staff, branch_id) do
      {:noreply, redirect_unavailable(socket)}
    else
      {:noreply, load(socket)}
    end
  end

  def handle_info({:faded, ids}, socket),
    do: {:noreply, assign(socket, fresh: MapSet.difference(socket.assigns.fresh, ids))}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp redirect_unavailable(socket) do
    staff = socket.assigns.current_staff
    branch = socket.assigns.current_branch

    socket
    |> cleanup()
    |> put_flash(:error, DelivestWeb.KitchenAccess.message(branch.id))
    |> redirect(to: DelivestWeb.KitchenAccess.fallback_path(staff, branch))
  end

  defp cleanup(socket) do
    branch = socket.assigns[:current_branch]
    staff = socket.assigns[:current_staff]

    if (connected?(socket) and branch) && staff do
      KitchenPresence.untrack_screen(self(), branch.id, staff)
      Orders.unsubscribe(branch.id)
      Kitchen.unsubscribe(branch.id)
      Kitchen.unsubscribe_availability(branch.id)
    end

    if timer = socket.assigns[:timer], do: Process.cancel_timer(timer)

    assign(socket, :timer, nil)
  end

  defp load(socket) do
    branch_id = socket.assigns.current_branch.id
    now = DateTime.utc_now()

    case Kitchen.working(branch_id) do
      nil ->
        assign(socket, kitchen: nil, tickets: [], upcoming: [], pending: %{}, now: now)

      kitchen ->
        tickets = Kitchen.list_cooking(branch_id)

        socket
        |> assign(
          kitchen: kitchen,
          upcoming: Kitchen.list_upcoming(branch_id, kitchen, now),
          pending: Kitchen.pending_ready(branch_id),
          now: now
        )
        |> greet(tickets)
        |> assign(tickets: tickets)
    end
  end

  defp greet(%{assigns: %{loaded: true}} = socket, tickets) do
    known = MapSet.new(socket.assigns.tickets, & &1.order.id)
    arrived = tickets |> MapSet.new(& &1.order.id) |> MapSet.difference(known)

    if MapSet.size(arrived) == 0 do
      socket
    else
      Process.send_after(self(), {:faded, arrived}, @highlight)

      socket
      |> assign(fresh: MapSet.union(socket.assigns.fresh, arrived))
      |> push_event("kitchen:new", %{})
    end
  end

  defp greet(socket, _tickets), do: assign(socket, loaded: connected?(socket))

  def staff_page_header(assigns) do
    ~H"""
    <.page_header subtitle={@current_branch.name}>
      <:actions>
        <span id="kitchen-clock" class="font-mono text-lg font-bold">
          {clock(@now, @current_branch.id)}
        </span>
        <.button
          variant="primary"
          id="kitchen-start"
          type="button"
          data-kitchen-start
          class="staff-button-sm"
        >
          <.icon name="hero-arrows-pointing-out" class="size-4" /> {gettext("Full screen")}
        </.button>
        <.button
          :if={
            Identity.can?(@current_staff, "delivery.read") or
              (Identity.can?(@current_staff, "branches.read") and
                 Identity.can?(@current_staff, "branches.update"))
          }
          variant="outline"
          id="kitchen-order-timing"
          navigate={~p"/staff/branches/#{@current_branch.slug}/edit/timing"}
          class="staff-button-sm"
        >{gettext("Order timing")}</.button>
        <.button
          variant="outline"
          id="kitchen-exit"
          navigate={DelivestWeb.KitchenAccess.fallback_path(@current_staff, @current_branch)}
          class="staff-button-sm"
        >{gettext("Exit")}</.button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="kitchen-screen" phx-hook="KitchenScreen" class="group flex flex-col">
      <div
        id="kitchen-offline"
        hidden
        phx-disconnected={JS.remove_attribute("hidden", to: "#kitchen-offline")}
        phx-connected={JS.set_attribute({"hidden", ""}, to: "#kitchen-offline")}
        role="alert"
        class="fixed inset-0 z-50 flex items-center justify-center bg-error p-8 text-center text-4xl font-black text-error-content"
      >
        {gettext("No connection — new orders will not arrive")}
      </div>

      <header
        id="kitchen-fullscreen-toolbar"
        class="flex-col items-stretch gap-2 border-b border-base-300 bg-base-100 px-4 py-3 sm:flex-row sm:items-center sm:justify-between sm:gap-4"
      >
        <h2 class="min-w-0 break-words text-2xl font-black">
          {gettext("Kitchen")} · {@current_branch.name}
        </h2>
        <div class="flex items-center justify-between gap-3">
          <span id="kitchen-fullscreen-clock" class="font-mono text-2xl font-bold">
            {clock(@now, @current_branch.id)}
          </span>
          <.button
            variant="outline"
            id="kitchen-stop"
            type="button"
            data-kitchen-stop
            class="staff-button-sm"
          >
            <.icon name="hero-arrows-pointing-in" class="size-4" /> {gettext("Exit full screen")}
          </.button>
        </div>
      </header>

      <div :if={is_nil(@kitchen)} class="flex flex-1 items-center justify-center p-8 text-center">
        <p id="kitchen-off" class="max-w-xl text-2xl text-base-content/60">
          {gettext(
            "The kitchen screen is off for this branch. Turn on «Kitchen works» in the branch settings."
          )}
        </p>
      </div>

      <div :if={@kitchen} class="flex flex-1 flex-col gap-4 p-2 lg:flex-row">
        <section class="min-w-0 flex-1">
          <.empty_state
            :if={@tickets == []}
            id="kitchen-empty"
            class="py-24 [&_[data-slot=empty-title]]:text-3xl"
            title={gettext("No orders to cook")}
          />

          <div id="kitchen-tickets" class="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
            <.ticket
              :for={ticket <- @tickets}
              ticket={ticket}
              now={@now}
              fresh={MapSet.member?(@fresh, ticket.order.id)}
              pending={Map.has_key?(@pending, ticket.order.id)}
            />
          </div>
        </section>

        <aside id="kitchen-upcoming" class="order-first min-w-0 shrink-0 lg:order-none lg:w-60">
          <details
            open
            class="rounded-box border border-base-300 bg-base-100 lg:border-0 lg:bg-transparent"
          >
            <summary class="cursor-pointer px-3 py-2 text-sm font-semibold lg:px-0">
              <h2 class="inline">
                {gettext("Coming to the kitchen")}
                <span class="text-base-content/60">({length(@upcoming)})</span>
              </h2>
            </summary>
            <div class="p-2 lg:p-0">
              <.empty_state :if={@upcoming == []} class="py-3" title={gettext("Nothing soon")} />
              <table :if={@upcoming != []} class="w-full table-fixed text-sm" data-slot="table">
                <thead class="border-b border-base-300 text-left text-xs text-base-content/70">
                  <tr>
                    <th scope="col" class="px-2 py-2">{gettext("Order number")}</th>
                    <th scope="col" class="px-2 py-2 text-right">{gettext("Time")}</th>
                  </tr>
                </thead>
                <tbody>
                  <tr
                    :for={%{order: order, sends_at: sends_at} <- @upcoming}
                    id={"upcoming-#{order.id}"}
                    class="border-b border-base-300"
                  >
                    <td class="px-2 py-2 font-semibold">#{Order.short_number(order)}</td>
                    <td class="px-2 py-2 text-right font-mono">
                      {clock(sends_at, @current_branch.id)}
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </details>
        </aside>
      </div>
    </div>
    """
  end

  attr :ticket, :map, required: true
  attr :now, DateTime, required: true
  attr :fresh, :boolean, default: false
  attr :pending, :boolean, default: false

  defp ticket(assigns) do
    assigns =
      assign(assigns,
        order: assigns.ticket.order,
        late: DateTime.compare(assigns.now, assigns.ticket.deadline) == :gt
      )

    ~H"""
    <article
      id={"ticket-#{@order.id}"}
      data-slot="card"
      class={[
        "flex flex-col rounded-box border-4 bg-base-100 shadow-sm transition",
        @late && "border-error bg-error/10",
        !@late && @fresh && "border-warning animate-pulse",
        !@late && !@fresh && "border-base-300",
        @pending && "opacity-60"
      ]}
    >
      <header class={[
        "flex items-start justify-between gap-2 rounded-t-box px-4 py-3",
        @late && "bg-error text-error-content"
      ]}>
        <div>
          <p class="text-3xl font-black">#{Order.short_number(@order)}</p>
          <p class="text-lg font-semibold">
            {OrderHelpers.fulfillment_label(@order.fulfillment_type)}
          </p>
        </div>
        <div class="text-right">
          <p class="font-mono text-3xl font-black">
            {clock(@ticket.deadline, @ticket.order.branch_id)}
          </p>
          <p class="text-lg">
            {gettext("cooking %{minutes} min", minutes: minutes_since(@ticket.started_at, @now))}
          </p>
        </div>
      </header>

      <ul class="flex-1 space-y-1 px-4 py-3">
        <li :for={item <- @order.items} class="flex gap-3 text-2xl leading-tight">
          <span class="font-black">{item.quantity}×</span>
          <span class="flex-1">
            {item.title}
            <span :if={item.gift} class="staff-badge staff-badge-accent align-middle">{gettext("gift")}</span>
            <span
              :for={name <- Delivest.Oms.OrderItem.modifier_names(item)}
              class="block text-lg text-base-content/70"
            >
              + {name}
            </span>
          </span>
        </li>
      </ul>

      <p
        :if={@order.comment not in [nil, ""]}
        class="mx-4 mb-3 rounded-box bg-warning/20 px-3 py-2 text-xl"
      >
        {@order.comment}
      </p>

      <div class="p-3">
        <.button
          :if={!@pending}
          variant="outline"
          id={"ready-#{@order.id}"}
          type="button"
          phx-click="ready"
          phx-value-id={@order.id}
          class="staff-button-success staff-button-lg h-16 w-full text-2xl"
        >
          {gettext("Done")}
        </.button>
        <div :if={@pending} class="flex items-center gap-3">
          <span class="flex-1 text-center text-2xl font-black text-success">
            {gettext("Done")} ✓
          </span>
          <.button
            variant="outline"
            id={"undo-#{@order.id}"}
            phx-hook="KitchenUndo"
            type="button"
            phx-click="undo"
            phx-value-id={@order.id}
            class="staff-button-lg h-16 text-xl"
          >
            {gettext("Undo")}
          </.button>
        </div>
      </div>
    </article>
    """
  end

  defp clock(%DateTime{} = at, branch_id),
    do: at |> LocalTime.local(branch_id) |> Calendar.strftime("%H:%M")

  defp minutes_since(at, now), do: max(0, div(DateTime.diff(now, at), 60))
end
