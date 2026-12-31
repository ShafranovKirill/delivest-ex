defmodule DelivestWeb.Staff.ProductLive.StopControl do
  use DelivestWeb, :html

  alias Delivest.Integrations.Crm
  alias Delivest.Net.ProductStop
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :product, :map, required: true
  attr :stops, :list, required: true
  attr :can_edit, :boolean, required: true
  attr :show_actions, :boolean, default: true
  attr :compact, :boolean, default: false
  attr :id, :string, default: nil

  def stop_control(assigns) do
    assigns =
      assign(assigns,
        manual: Enum.find(assigns.stops, &ProductStop.manual?/1),
        external: Enum.reject(assigns.stops, &ProductStop.manual?/1)
      )

    ~H"""
    <div
      id={@id || "product-stop-#{@product.id}"}
      class={
        if(@compact,
          do: "flex flex-wrap items-center gap-x-2 gap-y-1",
          else: "flex flex-wrap items-center gap-1"
        )
      }
    >
      <span
        :for={stop <- @external}
        class={
          if(@compact,
            do: "text-sm whitespace-nowrap text-base-content/65",
            else: "staff-badge staff-badge-warning staff-badge-sm whitespace-nowrap"
          )
        }
        title={gettext("Lifted in %{crm}", crm: crm_name(stop.source))}
      >
        {gettext("Stop in %{crm}", crm: crm_name(stop.source))}
      </span>

      <span
        :if={@manual}
        class={
          if(@compact,
            do: "text-sm font-medium whitespace-nowrap text-error",
            else: "staff-badge staff-badge-error staff-badge-sm whitespace-nowrap"
          )
        }
        title={author(@manual)}
      >
        {until_label(@manual, @compact)}
      </span>

      <.button
        :if={@manual && @can_edit && @show_actions}
        variant="outline"
        type="button"
        class={
          if(@compact,
            do: "product-stop-action staff-button-sm",
            else: "staff-button-sm"
          )
        }
        phx-click="resume"
        phx-value-id={@product.id}
        aria-label={
          if(@compact,
            do: gettext("Lift %{name} from the stop list", name: @product.name),
            else: gettext("Lift") <> ": " <> @product.name
          )
        }
      >
        {gettext("Lift")}
      </.button>

      <div :if={is_nil(@manual) && @can_edit && @show_actions}>
        <.button
          variant="outline"
          data-slot="dropdown-menu-trigger"
          aria-haspopup="menu"
          aria-controls={"product-stop-periods-#{@product.id}"}
          aria-expanded="false"
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
          type="button"
          class={
            if(@compact,
              do: "product-stop-action staff-button-sm",
              else: "staff-button-sm"
            )
          }
          popovertarget={"product-stop-periods-#{@product.id}"}
          aria-label={
            if(@compact,
              do: gettext("Add %{name} to the stop list", name: @product.name),
              else: gettext("Stop") <> ": " <> @product.name
            )
          }
          style={"anchor-name: --stop-periods-#{@product.id}"}
        >
          <.icon name={if(@compact, do: "hero-plus", else: "hero-no-symbol")} class="size-4" />
          {if @compact, do: gettext("Add"), else: gettext("Stop")}
          <.icon :if={@compact} name="hero-chevron-down" class="size-3" />
        </.button>
        <.action_menu_content
          id={"product-stop-periods-#{@product.id}"}
          popover="auto"
          class="w-48 rounded-box border border-base-300 bg-base-100 p-1 shadow"
          style={"position-anchor: --stop-periods-#{@product.id}; top: anchor(bottom); right: anchor(right); bottom: auto; left: auto; margin: .25rem 0 0; position-try-fallbacks: flip-block; background: var(--staff-popover-color, var(--color-base-100))"}
        >
          <.button
            variant="outline"
            type="button"
            phx-click="stop"
            phx-value-id={@product.id}
            phx-value-period="today"
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class="staff-button-sm w-full justify-start"
          >{gettext("Until end of day")}</.button>
          <.button
            variant="outline"
            type="button"
            phx-click="stop"
            phx-value-id={@product.id}
            phx-value-period="until_resumed"
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class="staff-button-sm w-full justify-start"
          >{gettext("Until lifted")}</.button>
        </.action_menu_content>
      </div>
    </div>
    """
  end

  defp until_label(%ProductStop{until: nil}, true), do: gettext("Until lifted")
  defp until_label(%ProductStop{until: nil}, false), do: gettext("In stop")

  defp until_label(%ProductStop{until: until}, true),
    do: gettext("Until %{time}", time: OrderHelpers.local_time(until))

  defp until_label(%ProductStop{until: until}, false),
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
