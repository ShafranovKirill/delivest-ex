defmodule DelivestWeb.KitchenControl do
  use DelivestWeb, :html

  alias Delivest.Oms.Order

  attr :status, :any, default: nil

  def kitchen_indicator(%{status: nil} = assigns), do: ~H""

  def kitchen_indicator(assigns) do
    ~H"""
    <span
      id="kitchen-indicator"
      title={label(@status)}
      class={[
        "hidden h-8 min-h-8 max-w-32 items-center gap-1.5 rounded-field px-2 py-1 text-xs font-semibold min-[720px]:flex",
        @status == :online && "bg-success/15 text-success",
        @status != :online && "bg-error/10 text-error"
      ]}
    >
      <span class={[
        "size-2 shrink-0 rounded-full",
        if(@status == :online, do: "bg-success", else: "bg-error")
      ]} />
      <span class="truncate">{label(@status)}</span>
    </span>
    """
  end

  attr :orders, :list, default: []
  attr :variant, :atom, default: :fixed
  attr :branch, :any, default: nil

  def kitchen_late_alert(%{variant: :header} = assigns) do
    assigns = assign(assigns, :timezone, Delivest.LocalTime.timezone(assigns.branch))

    ~H"""
    <details
      :if={@orders != []}
      id="kitchen-late-disclosure"
      class="kitchen-late-disclosure"
      name="staff-header-menu"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <%!-- admin-ui-guard: specialized native details summary preserves keyboard and disclosure behavior. --%>
      <summary
        class="staff-button staff-button-sm staff-button-outline"
        id="kitchen-late-trigger"
        aria-label={"#{gettext("The kitchen is late")} · #{length(@orders)}"}
        aria-controls="kitchen-late-orders"
        title={gettext("The kitchen is late")}
      >
        <.icon name="hero-fire" class="size-4 shrink-0" />
        <span>{length(@orders)}</span>
      </summary>
      <div id="kitchen-late-orders" class="kitchen-late-panel">
        <h3 class="font-semibold">{gettext("The kitchen is late")}</h3>
        <ul>
          <li :for={order <- @orders} id={"kitchen-late-#{order.id}"}>
            <.link
              patch={~p"/staff/b/#{@branch}/orders/#{order.id}"}
              class="staff-link font-mono"
            >#{Order.short_number(order)}</.link>
            <span class="tabular-nums staff-muted">
              {gettext("due %{time}",
                time: DelivestWeb.Staff.OrderLive.OrderHelpers.local_time(order.cook_by, @timezone)
              )}
            </span>
          </li>
        </ul>
      </div>
    </details>
    """
  end

  def kitchen_late_alert(assigns) do
    ~H"""
    <div
      :if={@orders != []}
      id="kitchen-late-orders"
      class="fixed inset-x-4 bottom-4 z-40 w-auto rounded-box border border-error bg-base-100 p-4 shadow-xl sm:left-auto sm:w-80"
    >
      <h3 class="flex items-center gap-2 font-bold text-error">
        <.icon name="hero-fire" class="size-5" /> {gettext("The kitchen is late")}
      </h3>
      <ul class="mt-2 space-y-1 text-sm">
        <li :for={order <- @orders} id={"kitchen-late-#{order.id}"} class="flex justify-between">
          <span class="font-mono font-bold">#{Order.short_number(order)}</span>
          <span class="tabular-nums text-base-content/70">
            {gettext("due %{time}",
              time:
                order.cook_by
                |> Delivest.LocalTime.local(order.branch_id)
                |> Calendar.strftime("%H:%M")
            )}
          </span>
        </li>
      </ul>
    </div>
    """
  end

  defp label(:online), do: gettext("Kitchen online")
  defp label({:offline, nil}), do: gettext("Kitchen")

  defp label({:offline, %DateTime{} = since}) do
    minutes = max(0, div(DateTime.diff(DateTime.utc_now(), since), 60))
    gettext("Kitchen · %{minutes} min", minutes: minutes)
  end
end
