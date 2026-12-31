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
      <.button
        :if={@compact && @can_edit && @show_actions}
        variant="outline"
        type="button"
        class="product-stop-trigger"
        data-stopped={to_string(@manual != nil || @external != [])}
        data-slot="dropdown-menu-trigger"
        aria-haspopup="menu"
        aria-controls={"product-stop-periods-#{@product.id}"}
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        popovertarget={"product-stop-periods-#{@product.id}"}
        title={compact_title(@manual, @external)}
        style={"anchor-name: --stop-periods-#{@product.id}"}
      >
        {if @manual || @external != [], do: gettext("In stop list"), else: gettext("Available")}
        <span class="sr-only">— {@product.name}</span>
        <.icon name="hero-chevron-down" class="product-stop-chevron size-3" />
      </.button>

      <span
        :if={@compact && (!@can_edit || !@show_actions)}
        class={if(@manual || @external != [], do: "text-error", else: "text-base-content/65")}
        title={compact_title(@manual, @external)}
      >{if @manual || @external != [], do: gettext("In stop list"), else: gettext("Available")}</span>

      <span
        :for={stop <- if(@compact, do: [], else: @external)}
        class="staff-badge staff-badge-warning staff-badge-sm whitespace-nowrap"
        title={gettext("Lifted in %{crm}", crm: crm_name(stop.source))}
      >
        {gettext("Stop in %{crm}", crm: crm_name(stop.source))}
      </span>

      <span
        :if={@manual && !@compact}
        class="staff-badge staff-badge-error staff-badge-sm whitespace-nowrap"
        title={author(@manual)}
      >
        {until_label(@manual, false)}
      </span>

      <.button
        :if={@manual && @can_edit && @show_actions && !@compact}
        variant="outline"
        type="button"
        class="staff-button-sm"
        phx-click="resume"
        phx-value-id={@product.id}
        aria-label={gettext("Lift") <> ": " <> @product.name}
      >
        {gettext("Lift")}
      </.button>

      <div :if={is_nil(@manual) && @can_edit && @show_actions && !@compact}>
        <.button
          variant="outline"
          data-slot="dropdown-menu-trigger"
          aria-haspopup="menu"
          aria-controls={"product-stop-periods-#{@product.id}"}
          aria-expanded="false"
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
          type="button"
          class="staff-button-sm"
          popovertarget={"product-stop-periods-#{@product.id}"}
          aria-label={gettext("Stop") <> ": " <> @product.name}
          style={"anchor-name: --stop-periods-#{@product.id}"}
        >
          <.icon name="hero-no-symbol" class="size-4" /> {gettext("Stop")}
        </.button>
      </div>
      <.action_menu_content
        :if={@can_edit && @show_actions && (@compact || is_nil(@manual))}
        id={"product-stop-periods-#{@product.id}"}
        popover="auto"
        class={
          if(@compact,
            do: "product-stop-menu w-64 rounded-box border border-base-300 bg-base-100 p-1 shadow",
            else: "w-48 rounded-box border border-base-300 bg-base-100 p-1 shadow"
          )
        }
        style={"position-anchor: --stop-periods-#{@product.id}; top: anchor(bottom); right: anchor(right); bottom: auto; left: auto; margin: .25rem 0 0; position-try-fallbacks: flip-block; background: var(--staff-popover-color, var(--color-base-100))"}
      >
        <%= if is_nil(@manual) do %>
          <.button
            variant="outline"
            type="button"
            phx-click="stop"
            phx-value-id={@product.id}
            phx-value-period="today"
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class={
              if(@compact,
                do: "staff-dropdown-item product-stop-menu-item",
                else: "staff-button-sm w-full justify-start"
              )
            }
          >{if @compact,
            do: gettext("In stop list until end of day"),
            else: gettext("Until end of day")}</.button>
          <.button
            variant="outline"
            type="button"
            phx-click="stop"
            phx-value-id={@product.id}
            phx-value-period="until_resumed"
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class={
              if(@compact,
                do: "staff-dropdown-item product-stop-menu-item",
                else: "staff-button-sm w-full justify-start"
              )
            }
          >{if @compact,
            do: gettext("In stop list without an end time"),
            else: gettext("Until lifted")}</.button>
        <% else %>
          <.button
            :if={@compact}
            variant="outline"
            type="button"
            phx-click="resume"
            phx-value-id={@product.id}
            popovertarget={"product-stop-periods-#{@product.id}"}
            popovertargetaction="hide"
            class="staff-dropdown-item product-stop-menu-item"
          >{if @external != [],
            do: gettext("Lift manual stop"),
            else: gettext("Remove from stop list")}</.button>
        <% end %>
        <p
          :for={stop <- if(@compact, do: @external, else: [])}
          class="px-2 py-1 text-xs text-base-content/65"
        >
          {gettext("Stop in %{crm}", crm: crm_name(stop.source))} · {gettext("Lifted in %{crm}",
            crm: crm_name(stop.source)
          )}
        </p>
      </.action_menu_content>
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

  defp compact_title(manual, external) do
    crm_details =
      Enum.map(external, fn stop ->
        gettext("Stop in %{crm}", crm: crm_name(stop.source)) <>
          " · " <>
          gettext("Lifted in %{crm}", crm: crm_name(stop.source))
      end)

    manual_details =
      if manual, do: [manual_detail(manual) <> " · " <> author(manual)], else: []

    Enum.join(crm_details ++ manual_details, "; ")
  end

  defp manual_detail(%ProductStop{until: nil}), do: gettext("Without an end time")
  defp manual_detail(stop), do: until_label(stop, true)

  defp crm_name(source) do
    case Crm.provider_name(source) do
      {:error, _reason} -> source
      name -> name
    end
  end
end
