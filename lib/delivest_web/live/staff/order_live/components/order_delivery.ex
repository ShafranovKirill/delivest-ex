defmodule DelivestWeb.Staff.OrderLive.Components.OrderDelivery do
  use DelivestWeb, :html

  alias Delivest.Couriers
  alias Delivest.Integrations.YandexDelivery
  alias DelivestWeb.Staff.CourierLive.LocationComponents
  alias DelivestWeb.Staff.Formatters

  attr :order, :map, required: true
  attr :delivery, :map, default: nil
  attr :yandex_claim, :map, default: nil
  attr :couriers, :list, default: []
  attr :estimable, :boolean, default: false
  attr :own_couriers_enabled, :boolean, default: false
  attr :searchable, :boolean, default: false
  attr :can_manage, :boolean, default: false

  def panel(assigns) do
    assigns =
      assign(assigns,
        assignable:
          assigns.can_manage and Couriers.assignable?(assigns.order) and
            not match?(%{provider: :yandex, external_id: nil}, assigns.delivery) and
            not match?(%{details: %{"lookup_review" => true}}, assigns.yandex_claim),
        courier_id: assigns.delivery && assigns.delivery.courier_id,
        cancel_price: Couriers.cancel_pending(assigns.order)
      )

    ~H"""
    <div
      id={"order-delivery-panel-#{@order.id}"}
      class="mx-3 sm:mx-4 mb-3 flex flex-wrap items-center gap-2 rounded-box border border-base-200 bg-base-200/40 px-3 py-2 text-sm"
    >
      <.icon name="hero-truck" class="size-4 text-base-content/50" />
      <span
        :if={is_nil(@yandex_claim)}
        id={"order-delivery-state-#{@order.id}"}
        class={["staff-badge staff-badge-sm font-medium", delivery_badge(@delivery)]}
      >
        {delivery_label(@delivery)}
      </span>
      <span :if={@delivery && @delivery.courier} class="font-medium">
        {@delivery.courier.name || @delivery.courier.login}
      </span>
      <.yandex_courier
        :if={@yandex_claim}
        delivery={@yandex_claim}
        show_contact={@order.status not in [:completed, :cancelled]}
      />
      <span
        :if={is_nil(@delivery) and provider_failed?(@order)}
        id={"order-delivery-failed-#{@order.id}"}
        class="text-xs text-error"
      >
        {gettext("Yandex Delivery did not take the last request")}
      </span>
      <div
        :if={@cancel_price}
        id={"order-paid-cancel-#{@order.id}"}
        class="basis-full flex flex-wrap items-center gap-2 text-error"
      >
        <.icon name="hero-exclamation-triangle" class="size-4" />
        {gettext("Cancelling the Yandex courier is paid: %{price}",
          price: Delivest.Money.format(@cancel_price)
        )}
        <button
          :if={@can_manage}
          type="button"
          id={"order-confirm-paid-cancel-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-danger"
          phx-click="request_paid_cancel"
          phx-value-order-id={@order.id}
        >
          {gettext("Confirm the paid cancel")}
        </button>
      </div>
      <div
        :if={
          @assignable and
            (@own_couriers_enabled or @estimable or
               (@delivery && @delivery.status == :assigned))
        }
        class="ml-auto flex flex-wrap items-center gap-2"
      >
        <button
          :if={is_nil(@delivery) and (@own_couriers_enabled or @estimable)}
          type="button"
          id={"order-find-courier-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-primary"
          phx-click="find_courier"
          phx-value-order-id={@order.id}
        >
          <.icon name="hero-magnifying-glass" class="size-3.5" /> {gettext("Find a courier")}
        </button>
        <button
          :if={@estimable and is_nil(@delivery)}
          type="button"
          id={"order-estimate-delivery-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-ghost"
          phx-click="estimate_delivery"
          phx-value-order-id={@order.id}
        >
          <.icon name="hero-calculator" class="size-3.5" /> {gettext("Estimate delivery")}
        </button>
        <form
          :if={
            @own_couriers_enabled and @couriers != [] and
              (is_nil(@delivery) or @delivery.status != :picked_up)
          }
          id={"order-assign-courier-#{@order.id}"}
          class="staff-combobox-field min-w-0"
          phx-change="assign_courier"
          phx-value-order-id={@order.id}
        >
          <select
            id={"order-courier-select-#{@order.id}"}
            name="courier_id"
            class="staff-select staff-select-xs"
            aria-label={gettext("Assign a courier")}
          >
            <option value="" disabled selected={is_nil(@courier_id)}>
              {gettext("Assign a courier")}
            </option>
            <option
              :for={courier <- @couriers}
              value={courier.id}
              selected={courier.id == @courier_id}
            >
              {courier.name || courier.login}
            </option>
          </select>
          <div
            :if={@searchable}
            id={"order-courier-combobox-#{@order.id}"}
            phx-hook="StaffSelectCombobox"
            phx-update="ignore"
            data-module={~p"/assets/js/shadcn_combobox.js"}
            data-select={"order-courier-select-#{@order.id}"}
            data-label={gettext("Assign a courier")}
            data-empty={gettext("Nothing found")}
          />
        </form>
        <button
          :if={@delivery && @delivery.status == :assigned}
          type="button"
          id={"order-unassign-courier-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-ghost text-error hover:bg-error/10"
          phx-click="unassign_courier"
          phx-value-order-id={@order.id}
        >
          {gettext("Remove the courier")}
        </button>
      </div>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :delivery, :map, required: true
  attr :positions, :list, required: true
  attr :pickup, :map, default: nil

  def location(assigns) do
    assigns =
      assign(assigns,
        position: Enum.find(assigns.positions, &(&1.id == assigns.delivery.courier_id))
      )

    ~H"""
    <div id={"order-courier-location-#{@order.id}"} class="mx-3 sm:mx-4 mb-3 space-y-1">
      <p :if={is_nil(@position)} class="text-xs text-base-content/60">
        {gettext(
          "The courier location is not known: the courier page is closed or the location is off"
        )}
      </p>
      <LocationComponents.location_age :if={@position} at={@position.at} />
      <LocationComponents.couriers_map
        :if={@position}
        id={"order-courier-map-#{@order.id}"}
        from={@pickup}
        to={located(@order.address)}
        positions={[@position]}
        courier_id={@delivery.courier_id}
        class="h-56"
      />
    </div>
    """
  end

  def tracked?(%{provider: :staff, status: status}), do: status in [:assigned, :picked_up]
  def tracked?(_delivery), do: false

  defp located(%{latitude: lat, longitude: lng} = address) when is_float(lat) and is_float(lng),
    do: address

  defp located(_address), do: nil

  attr :delivery, :map, required: true
  attr :show_contact, :boolean, required: true

  defp yandex_courier(assigns) do
    assigns =
      assign(assigns,
        details: assigns.delivery.details || %{},
        returning: YandexDelivery.returning?(assigns.delivery)
      )

    ~H"""
    <span
      id={"order-yandex-claim-state-#{@delivery.order_id}"}
      class="staff-badge staff-badge-sm staff-badge-ghost"
    >
      {if @details["lookup_review"],
        do: gettext("Check the request in Yandex Delivery"),
        else: gettext("Yandex claim: %{status}", status: yandex_claim_label(@details["status"]))}
    </span>
    <span
      :if={@show_contact and @details["performer"]}
      id={"order-yandex-courier-#{@delivery.order_id}"}
    >
      <span class="font-medium">{@details["performer"]["name"]}</span>
      <span :if={@details["performer"]["car"]} class="text-base-content/60">
        · {@details["performer"]["car"]}
      </span>
    </span>
    <a
      :if={@show_contact and @details["phone"]}
      href={"tel:#{@details["phone"]}"}
      class="staff-link staff-link-hover inline-flex items-center gap-1"
    >
      <.icon name="hero-phone" class="size-3.5" /> {courier_phone(@details["phone"])}
    </a>
    <span
      :if={eta = @show_contact && point_eta(@details)}
      id={"order-yandex-eta-#{@delivery.order_id}"}
    >
      {gettext("arrives by %{time}", time: Formatters.local_time(eta))}
    </span>
    <span :if={@details["price"]} class="text-base-content/60">
      {@details["price"]} ₽
    </span>
    <a
      :if={@show_contact and @details["tracking_url"]}
      href={@details["tracking_url"]}
      target="_blank"
      rel="noopener"
      class="staff-link staff-link-primary"
    >
      {gettext("Tracking")}
    </a>
    <span
      :if={@show_contact and @returning and @details["status"] != "returned_finish"}
      id={"order-yandex-returning-#{@delivery.order_id}"}
      class="staff-badge staff-badge-sm staff-badge-error"
    >
      {gettext("The courier is bringing the order back")}
    </span>
    """
  end

  defp yandex_claim_label(status) do
    case YandexDelivery.state(status) do
      :searching -> gettext("Looking for a courier")
      :assigned -> gettext("Courier assigned")
      :picked_up -> gettext("Courier is on the way")
      :delivered -> gettext("Delivered")
      :lost -> gettext("Courier not found")
      :failed -> gettext("Delivery failed")
      :cancelled -> gettext("Cancelled")
      :returning -> gettext("Returning to the restaurant")
      :returned_finished -> gettext("Returned to the restaurant")
    end
  end

  defp courier_phone(phone) do
    case String.split(phone, ",,", parts: 2) do
      [number, ext] -> gettext("%{number} ext. %{ext}", number: number, ext: ext)
      [number] -> number
    end
  end

  defp provider_failed?(%{deliveries: deliveries}) when is_list(deliveries),
    do: match?(%{provider: :yandex, close_reason: :provider_error}, List.last(deliveries))

  defp provider_failed?(_order), do: false

  defp delivery_label(nil), do: gettext("No courier yet")

  defp delivery_label(%{status: :searching, provider: :yandex}),
    do: gettext("Looking for a Yandex courier")

  defp delivery_label(%{status: :searching}), do: gettext("Looking for a courier")
  defp delivery_label(%{status: :assigned}), do: gettext("Courier assigned")
  defp delivery_label(%{status: :picked_up}), do: gettext("Courier is on the way")

  defp delivery_badge(nil), do: "staff-badge-ghost"
  defp delivery_badge(%{status: :searching}), do: "staff-badge-warning"
  defp delivery_badge(%{status: :assigned}), do: "staff-badge-info"
  defp delivery_badge(%{status: :picked_up}), do: "staff-badge-success"

  defp point_eta(%{"point_eta" => value}) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> datetime
      _error -> nil
    end
  end

  defp point_eta(_details), do: nil
end
