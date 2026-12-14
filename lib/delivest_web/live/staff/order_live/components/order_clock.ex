defmodule DelivestWeb.Staff.OrderLive.Components.OrderClock do
  use DelivestWeb, :html

  alias Delivest.Oms.OrderDeadline
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :order, :map, required: true
  attr :status, :atom, required: true
  attr :delivery_minutes, :integer, required: true
  attr :timezone, :string, default: nil

  def order_clock(%{status: :created} = assigns) do
    assigns =
      assign(assigns, :deadline, display_deadline(assigns.order, assigns.delivery_minutes))

    ~H"""
    <span
      id={"order-clock-#{@order.id}"}
      phx-hook=".OrderClock"
      data-mode="waiting"
      data-at={DateTime.to_iso8601(@order.inserted_at)}
      data-text={gettext("waiting %{minutes} min", minutes: "%{minutes}")}
      class={clock_class()}
    ></span>
    <span
      id={"order-deadline-clock-#{@order.id}"}
      phx-hook=".OrderClock"
      data-mode="deadline"
      data-only-late="true"
      data-at={DateTime.to_iso8601(@deadline)}
      data-text={gettext("%{minutes} min left", minutes: "%{minutes}")}
      data-late-text={gettext("%{minutes} min late", minutes: "%{minutes}")}
      hidden={DateTime.compare(@deadline, DateTime.utc_now()) != :lt}
      class={[clock_class(), "order-deadline-clock"]}
    ></span>
    """
  end

  def order_clock(%{status: status} = assigns)
      when status in [:accepted, :preparing, :ready, :delivering] do
    deadline = display_deadline(assigns.order, assigns.delivery_minutes)
    assigns = assign(assigns, deadline: deadline)

    ~H"""
    <span class="text-xs text-base-content/60 tabular-nums">
      {gettext("due %{time}", time: OrderHelpers.local_time(@deadline, @timezone))}
    </span>
    <span
      id={"order-clock-#{@order.id}"}
      phx-hook=".OrderClock"
      data-mode="deadline"
      data-at={DateTime.to_iso8601(@deadline)}
      data-text={gettext("%{minutes} min left", minutes: "%{minutes}")}
      data-late-text={gettext("%{minutes} min late", minutes: "%{minutes}")}
      class={[clock_class(), "order-deadline-clock"]}
    ></span>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".OrderClock">
      export default {
        mounted() {
          this.tick()
          this.timer = setInterval(() => this.tick(), 15000)
        },
        updated() {
          this.tick()
        },
        destroyed() {
          clearInterval(this.timer)
        },
        tick() {
          const { mode, at, text, lateText, onlyLate } = this.el.dataset
          const minutes = Math.round((Date.parse(at) - Date.now()) / 60000)
          if (onlyLate === "true") this.el.hidden = minutes >= 0

          if (mode === "since") {
            this.el.textContent = text.replace("%{minutes}", Math.max(0, -minutes))
            return
          }

          if (mode === "waiting") {
            const waited = Math.max(0, -minutes)
            this.el.dataset.tone = waited >= 7 ? "late" : waited >= 3 ? "warn" : "ok"
            this.el.textContent = text.replace("%{minutes}", waited)
          } else {
            this.el.dataset.tone = minutes < 0 ? "late" : minutes <= 10 ? "warn" : "ok"
            this.el.textContent = (minutes < 0 ? lateText : text).replace("%{minutes}", Math.abs(minutes))
          }
        }
      }
    </script>
    """
  end

  def order_clock(assigns), do: ~H""

  def display_deadline(
        %{fulfillment_type: :delivery, promised_delivery_at: %DateTime{} = at},
        _minutes
      ),
      do: at

  def display_deadline(order, minutes), do: OrderDeadline.at(order, minutes)

  attr :order, :map, required: true
  attr :since, DateTime, required: true

  def kitchen_clock(assigns) do
    ~H"""
    <span
      id={"order-kitchen-clock-#{@order.id}"}
      phx-hook=".OrderClock"
      data-mode="since"
      data-at={DateTime.to_iso8601(@since)}
      data-text={gettext("in the kitchen %{minutes} min", minutes: "%{minutes}")}
      class="staff-badge staff-badge-sm staff-badge-ghost tabular-nums"
    ></span>
    """
  end

  defp clock_class do
    "staff-badge staff-badge-sm h-auto min-h-5 whitespace-nowrap font-semibold tabular-nums border-0 " <>
      "data-[tone=ok]:bg-success/15 data-[tone=ok]:text-success " <>
      "data-[tone=warn]:bg-warning data-[tone=warn]:text-warning-content " <>
      "data-[tone=late]:bg-error data-[tone=late]:text-error-content"
  end
end
