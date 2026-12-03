defmodule DelivestWeb.Staff.CourierLive.Board do
  use DelivestWeb, :live_view

  on_mount {DelivestWeb.Hooks.GatewayArea, :couriers}

  import DelivestWeb.Staff.FoundationComponents, only: [confirm_dialog: 1, status_badge: 1]

  alias Delivest.Oms.Order

  alias Delivest.{Couriers, Identity}
  alias DelivestWeb.CourierPresence
  alias DelivestWeb.Staff.CourierLive.LocationComponents
  alias DelivestWeb.Staff.OrderLive.{OrderHelpers, StatusErrors}

  on_mount {DelivestWeb.Hooks.Permission, "orders.update"}

  @tick_ms 30_000

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id

    if connected?(socket) do
      Couriers.subscribe(branch_id)
      CourierPresence.subscribe(branch_id)
      :timer.send_interval(@tick_ms, :tick)
    end

    {:ok, branch} = Identity.get_branch(branch_id, preload: :info)

    {:ok,
     socket
     |> assign(page_title: gettext("Couriers"), pickup: branch.info, settlement: nil)
     |> load()}
  end

  @impl true
  def handle_event("request_settlement", %{"id" => courier_id}, socket) do
    courier = Enum.find(socket.assigns.couriers, &(&1.id == courier_id))
    balance = Map.get(socket.assigns.balances, courier_id, Couriers.empty_balance())

    if courier && balance.orders > 0 do
      {:noreply, assign(socket, settlement: %{courier: courier, balance: balance})}
    else
      {:noreply, load(socket)}
    end
  end

  def handle_event("cancel_settlement", _params, socket),
    do: {:noreply, assign(socket, settlement: nil)}

  def handle_event("settle", _params, %{assigns: %{settlement: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("settle", _params, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns
    %{courier: courier, balance: balance} = socket.assigns.settlement
    socket = assign(socket, settlement: nil)

    result =
      if staff = Identity.fresh_staff(staff) do
        Couriers.settle(staff, branch.id, courier.id, balance)
      else
        {:error, :forbidden}
      end

    socket =
      case result do
        {:ok, settlement} ->
          put_flash(
            socket,
            :info,
            gettext("Accepted %{amount}", amount: OrderHelpers.money(settlement.cash_amount))
          )

        {:error, :nothing_to_settle} ->
          put_flash(socket, :error, gettext("Nothing to accept"))

        {:error, :settlement_mismatch} ->
          put_flash(socket, :error, gettext("The balance changed. Review it and confirm again."))

        error ->
          put_flash(socket, :error, StatusErrors.message(error))
      end

    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:deliveries_changed, _branch_id}, socket), do: {:noreply, load(socket)}
  def handle_info({:courier_presence, _branch_id}, socket), do: {:noreply, locate(socket)}
  def handle_info(:tick, socket), do: {:noreply, locate(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    branch_id = socket.assigns.current_branch.id
    couriers = Couriers.list_couriers(branch_id)

    socket
    |> assign(
      couriers: couriers,
      carrying: Couriers.list_carrying(branch_id),
      balances: Couriers.balances(branch_id, Enum.map(couriers, & &1.id))
    )
    |> locate()
  end

  defp locate(socket) do
    %{current_branch: branch, couriers: couriers} = socket.assigns
    positions = CourierPresence.positions(branch.id, couriers)

    socket
    |> assign(online: CourierPresence.online(branch.id), positions: positions)
    |> push_event("courier_positions", %{positions: positions})
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header title={gettext("Couriers")} subtitle={@current_branch.name} />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="couriers-board" class="grid items-start gap-4 xl:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
      <div class="min-w-0">
        <.empty_state
          :if={@couriers == []}
          id="couriers-empty"
          title={
            gettext(
              "The branch has no couriers. Give a role with the deliveries permission to staff."
            )
          }
        />
        <.table
          :if={@couriers != []}
          id="couriers"
          rows={@couriers}
          row_id={&"courier-#{&1.id}"}
        >
          <:col :let={courier} label={gettext("Employee")}>
            <p class="font-semibold">{courier.name || courier.login}</p>
            <a :if={courier.phone} href={"tel:#{courier.phone}"} class="text-sm hover:underline">
              {courier.phone}
            </a>
            <.carrying courier={courier} deliveries={Map.get(@carrying, courier.id, [])} />
          </:col>
          <:col :let={courier} label={gettext("Status")}>
            <% presence = @online[courier.id] %>
            <div class="space-y-1" id={"courier-#{courier.id}-status"}>
              <.status_badge
                id={"courier-#{courier.id}-presence"}
                label={if(presence, do: gettext("online"), else: gettext("offline"))}
                tone={if(presence, do: :success, else: :muted)}
              />
              <LocationComponents.location_age
                :if={presence && presence.position}
                id={"courier-#{courier.id}-age"}
                at={presence.position.at}
              />
            </div>
          </:col>
          <:col :let={courier} label={gettext("Cash")} numeric>
            <% balance = Map.get(@balances, courier.id, Couriers.empty_balance()) %>
            <span
              id={balance.orders > 0 && "courier-#{courier.id}-cash"}
              class="whitespace-nowrap font-mono"
            >
              {OrderHelpers.money(balance.cash)}
            </span>
          </:col>
          <:col :let={courier} label={gettext("Terminal")} numeric>
            <span class="whitespace-nowrap font-mono">
              {OrderHelpers.money(Map.get(@balances, courier.id, Couriers.empty_balance()).card)}
            </span>
          </:col>
          <:action :let={courier}>
            <% balance = Map.get(@balances, courier.id, Couriers.empty_balance()) %>
            <button
              :if={balance.orders > 0}
              id={"settle-#{courier.id}"}
              type="button"
              phx-click="request_settlement"
              phx-value-id={courier.id}
              class="staff-button staff-button-sm staff-button-primary whitespace-nowrap"
            >
              {gettext("Accept cash")}
            </button>
          </:action>
        </.table>
      </div>
      <div class="min-w-0">
        <LocationComponents.couriers_map
          id="couriers-map"
          from={@pickup}
          positions={@positions}
          class="h-72 sm:h-96"
        />
      </div>
      <.confirm_dialog
        :if={@settlement}
        id="courier-settlement"
        role="alertdialog"
        title={gettext("Cash")}
        message={
          gettext("Accept %{amount} in cash from %{name}?",
            amount: OrderHelpers.money(@settlement.balance.cash),
            name: @settlement.courier.name || @settlement.courier.login
          )
        }
        action={gettext("Accept cash")}
        cancel={gettext("Cancel")}
        danger={false}
        stay_event="cancel_settlement"
        action_event="settle"
      />
    </div>
    """
  end

  attr :courier, :map, required: true
  attr :deliveries, :list, required: true

  defp carrying(assigns) do
    ~H"""
    <ul :if={@deliveries != []} class="mt-1 flex flex-wrap gap-2">
      <li :for={delivery <- @deliveries} id={"courier-#{@courier.id}-order-#{delivery.order.id}"}>
        <span class={[
          "staff-badge staff-badge-sm h-auto min-h-5 whitespace-normal border font-medium leading-tight",
          OrderHelpers.status_color(delivery.order.status)
        ]}>
          #{Order.short_number(delivery.order)} · {OrderHelpers.status_label(delivery.order.status)}
        </span>
      </li>
    </ul>
    """
  end
end
