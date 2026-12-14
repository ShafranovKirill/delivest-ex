defmodule DelivestWeb.Staff.ProductLive.StopControl do
  use DelivestWeb, :html

  alias Delivest.Integrations.Crm
  alias Delivest.Net.ProductStop
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :product, :map, required: true
  attr :stops, :list, required: true
  attr :can_edit, :boolean, required: true
  attr :show_actions, :boolean, default: true
  attr :id, :string, default: nil

  def stop_control(assigns) do
    assigns =
      assign(assigns,
        manual: Enum.find(assigns.stops, &ProductStop.manual?/1),
        external: Enum.reject(assigns.stops, &ProductStop.manual?/1)
      )

    ~H"""
    <div id={@id || "product-stop-#{@product.id}"} class="flex flex-wrap items-center gap-1">
      <span
        :for={stop <- @external}
        class="staff-badge staff-badge-warning staff-badge-sm whitespace-nowrap"
        title={gettext("Lifted in %{crm}", crm: crm_name(stop.source))}
      >
        {gettext("Stop in %{crm}", crm: crm_name(stop.source))}
      </span>

      <span
        :if={@manual}
        class="staff-badge staff-badge-error staff-badge-sm whitespace-nowrap"
        title={author(@manual)}
      >
        {until_label(@manual)}
      </span>

      <button
        :if={@manual && @can_edit && @show_actions}
        type="button"
        class="staff-button staff-button-ghost staff-button-sm"
        phx-click="resume"
        phx-value-id={@product.id}
        aria-label={gettext("Lift") <> ": " <> @product.name}
      >
        {gettext("Lift")}
      </button>

      <div :if={is_nil(@manual) && @can_edit && @show_actions}>
        <button
          data-slot="dropdown-menu-trigger"
          aria-haspopup="menu"
          aria-controls={"product-stop-periods-#{@product.id}"}
          aria-expanded="false"
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
          type="button"
          class="staff-button staff-button-ghost staff-button-sm"
          popovertarget={"product-stop-periods-#{@product.id}"}
          aria-label={gettext("Stop") <> ": " <> @product.name}
          style={"anchor-name: --stop-periods-#{@product.id}"}
        >
          <.icon name="hero-no-symbol" class="size-4" /> {gettext("Stop")}
        </button>
        <.action_menu_content
          id={"product-stop-periods-#{@product.id}"}
          popover="auto"
          class="w-48 rounded-box border border-base-300 bg-base-100 p-1 shadow"
          style={"position-anchor: --stop-periods-#{@product.id}; top: anchor(bottom); right: anchor(right); bottom: auto; left: auto; margin: .25rem 0 0; position-try-fallbacks: flip-block; background: var(--staff-popover-color, var(--color-base-100))"}
        >
          <button
            type="button"
            phx-click="stop"
            phx-value-id={@product.id}
            phx-value-period="today"
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class="staff-button staff-button-ghost staff-button-sm w-full justify-start"
          >{gettext("Until end of day")}</button>
          <button
            type="button"
            phx-click="stop"
            phx-value-id={@product.id}
            phx-value-period="until_resumed"
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class="staff-button staff-button-ghost staff-button-sm w-full justify-start"
          >{gettext("Until lifted")}</button>
        </.action_menu_content>
      </div>
    </div>
    """
  end

  defp until_label(%ProductStop{until: nil}), do: gettext("In stop")

  defp until_label(%ProductStop{until: until}),
    do: gettext("Stop until %{time}", time: OrderHelpers.local_time(until))

  defp author(%ProductStop{staff: %{name: name}, inserted_at: at}) when is_binary(name),
    do: "#{name}, #{OrderHelpers.local_datetime(at)}"

  defp author(%ProductStop{inserted_at: at}), do: OrderHelpers.local_datetime(at)

  defp crm_name(source) do
    case Crm.provider_name(source) do
      {:error, _reason} -> source
      name -> name
    end
  end
end
