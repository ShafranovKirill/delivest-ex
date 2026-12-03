defmodule DelivestWeb.Staff.DeliveryLive.Zones do
  use DelivestWeb, :live_view
  import DelivestWeb.Staff.FoundationComponents, only: [form_section: 1]

  alias Delivest.{Delivery, Identity, Money}
  alias Delivest.Delivery.Conditions
  alias Delivest.Oms.OrderTiming
  alias DelivestWeb.Staff.DeliveryLive.ZonePanel

  on_mount {DelivestWeb.Hooks.Permission, "delivery.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id
    settings = Delivery.get_settings(branch_id)
    zones = Delivery.list_zones(branch_id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Delivery zones"),
       can_edit:
         Identity.can?(Identity.fresh_staff(socket.assigns.current_staff), "delivery.update"),
       branch_point: branch_point(branch_id),
       address_map: Delivest.Integrations.Dadata.active?()
     )
     |> assign_settings(settings)
     |> assign_timing()
     |> assign_zones(zones, zones |> List.first() |> then(&(&1 && &1.id)))}
  end

  def handle_event("timing_change", %{"order_timing" => params}, socket),
    do:
      {:noreply,
       assign(socket, timing_params: params, timing_form: to_form(params, as: "order_timing"))}

  def handle_event("save_timing", %{"order_timing" => params}, socket) do
    case OrderTiming.update_delivery(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           params
         ) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> assign_timing()
         |> put_flash(:info, gettext("Delivery time saved"))
         |> push_event("staff:form-saved", %{id: "delivery-timing-form"})}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(timing_params: params, timing_form: to_form(params, as: "order_timing"))
         |> put_flash(:error, gettext("Check the time settings"))
         |> push_event("staff:form-failed", %{id: "delivery-timing-form"})}
    end
  end

  @impl true
  def handle_event("mode", %{"delivery" => params}, socket),
    do: {:noreply, assign_settings_form(socket, params)}

  def handle_event("save_settings", %{"delivery" => params}, socket) do
    attrs = Map.take(params, ["mode", "show_zones", "outside_zones"])

    attrs =
      if Map.has_key?(params, "price"),
        do: Map.put(attrs, "thresholds", Conditions.to_thresholds(params)),
        else: attrs

    case Delivery.update_settings(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           attrs
         ) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign_settings(settings)
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "delivery-settings"})}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign_settings_form(params)
         |> put_flash(:error, error_message(reason))
         |> push_event("staff:form-failed", %{id: "delivery-settings"})}
    end
  end

  def handle_event("add_radius_zone", %{"radius" => radius}, socket) do
    case Delivery.create_radius_zone(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           radius
         ) do
      {:ok, zone} ->
        {:noreply,
         socket |> reload_zones(zone.id) |> push_zones() |> push_event("staff:form-saved", %{})}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("draw_zone", _params, socket),
    do: {:noreply, push_event(socket, "zones:draw", %{})}

  def handle_event("zone_drawn", %{"polygon" => polygon}, socket) do
    case Delivery.create_zone(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           polygon
         ) do
      {:ok, zone} ->
        {:noreply, socket |> reload_zones(zone.id) |> push_zones()}

      {:error, reason} ->
        {:noreply, socket |> push_zones() |> put_flash(:error, error_message(reason))}
    end
  end

  def handle_event("zone_shape", %{"id" => id, "polygon" => polygon}, socket) do
    case Delivery.update_zone_polygon(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           id,
           polygon
         ) do
      {:ok, _zone} ->
        {:noreply, reload_zones(socket, id)}

      {:error, reason} ->
        {:noreply, socket |> push_zones() |> put_flash(:error, error_message(reason))}
    end
  end

  def handle_event("zone_selected", %{"id" => id}, socket),
    do: {:noreply, select(socket, id)}

  def handle_event("select_zone", %{"id" => id}, socket),
    do: {:noreply, socket |> select(id) |> push_zones()}

  def handle_event("reorder_zones", %{"ids" => ids}, socket) do
    case Delivery.reorder_zones(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           ids
         ) do
      {:ok, zones} ->
        {:noreply, socket |> assign_zones(zones, socket.assigns.selected_id) |> push_zones()}

      {:error, reason} ->
        {:noreply,
         socket
         |> reload_zones(socket.assigns.selected_id)
         |> push_zones()
         |> put_flash(:error, error_message(reason))}
    end
  end

  def handle_event("move_zone", %{"id" => id, "direction" => direction}, socket) do
    ids = Enum.map(socket.assigns.zones, & &1.id)
    index = Enum.find_index(ids, &(&1 == id))
    target = if direction == "up", do: index && index - 1, else: index && index + 1

    if is_integer(target) and target >= 0 and target < length(ids) do
      reordered = List.replace_at(ids, index, Enum.at(ids, target)) |> List.replace_at(target, id)
      handle_event("reorder_zones", %{"ids" => reordered}, socket)
    else
      {:noreply, socket}
    end
  end

  def handle_event("save_zone", %{"zone" => params}, socket) do
    attrs =
      params
      |> Map.take(["name", "color", "enabled", "delivery_minutes", "radius_km"])
      |> Map.put("thresholds", Conditions.to_thresholds(params))

    staff = Identity.fresh_staff(socket.assigns.current_staff)

    case Delivery.update_zone(staff, branch_id(socket), socket.assigns.selected_id, attrs) do
      {:ok, zone} ->
        {:noreply,
         socket
         |> reload_zones(zone.id)
         |> push_zones()
         |> put_flash(:info, gettext("Zone saved"))
         |> push_event("staff:form-saved", %{id: "delivery-zone-form"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(zone_form: to_form(changeset, as: "zone"))
         |> push_event("staff:form-failed", %{id: "delivery-zone-form"})}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message(reason))
         |> push_event("staff:form-failed", %{id: "delivery-zone-form"})}
    end
  end

  def handle_event("delete_zone", %{"id" => id}, socket) do
    case Delivery.delete_zone(
           Identity.fresh_staff(socket.assigns.current_staff),
           branch_id(socket),
           id
         ) do
      {:ok, _zone} -> {:noreply, socket |> reload_zones(nil) |> push_zones()}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp branch_id(socket), do: socket.assigns.current_branch.id

  defp assign_timing(socket) do
    settings = OrderTiming.get(branch_id(socket))

    fixed =
      case Identity.get_branch(branch_id(socket), preload: :info) do
        {:ok, branch} -> branch.info && branch.info.delivery_time
        _ -> nil
      end

    params = %{
      "mode" => to_string(settings.mode),
      "fixed_delivery_minutes" => fixed || 60,
      "travel_minutes" => settings.travel_minutes
    }

    assign(socket, timing_params: params, timing_form: to_form(params, as: "order_timing"))
  end

  defp branch_point(branch_id) do
    case Delivery.branch_point(branch_id) do
      {lat, lng} -> %{lat: lat, lng: lng}
      nil -> %{lat: nil, lng: nil}
    end
  end

  defp assign_settings(socket, settings) do
    params =
      settings.thresholds
      |> Conditions.from_thresholds()
      |> Map.merge(%{
        "mode" => to_string(settings.mode),
        "show_zones" => settings.show_zones,
        "outside_zones" => settings.outside_zones
      })

    socket
    |> assign(settings: settings, manual_address: settings.map_address == false)
    |> assign_settings_form(params)
  end

  defp assign_settings_form(socket, params) do
    assign(socket,
      mode: if(params["mode"] == "zones", do: :zones, else: :flat),
      outside_zones: params["outside_zones"] in [true, "true"],
      settings_form: to_form(params, as: "delivery")
    )
  end

  defp reload_zones(socket, selected_id) do
    zones = Delivery.list_zones(branch_id(socket))

    selected_id =
      if Enum.any?(zones, &(&1.id == selected_id)), do: selected_id, else: first_id(zones)

    assign_zones(socket, zones, selected_id)
  end

  defp first_id([zone | _]), do: zone.id
  defp first_id([]), do: nil

  defp assign_zones(socket, zones, selected_id) do
    socket
    |> assign(zones: zones)
    |> select(selected_id)
  end

  defp select(socket, id) do
    zone = Enum.find(socket.assigns.zones, &(&1.id == id))
    assign(socket, selected_id: zone && zone.id, zone_form: zone && zone_form(zone))
  end

  defp zone_form(zone) do
    zone
    |> Map.take([:name, :color, :enabled, :delivery_minutes, :radius_km])
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
    |> Map.merge(Conditions.from_thresholds(zone.thresholds))
    |> to_form(as: "zone")
  end

  defp push_zones(socket),
    do:
      push_event(socket, "zones:reset", %{
        zones: Enum.map(socket.assigns.zones, &zone_json/1),
        selected: socket.assigns.selected_id
      })

  defp zone_json(zone),
    do: %{id: zone.id, color: zone.color, enabled: zone.enabled, polygon: zone.polygon}

  defp error_message(:forbidden), do: gettext("Permission denied")

  defp error_message(:invalid_zone_order),
    do: gettext("Zone order changed; refresh and try again")

  defp error_message(:no_branch_point),
    do: gettext("Set the branch address on the map first, the radius is counted from it")

  defp error_message(%Ecto.Changeset{} = changeset), do: changeset_message(changeset)
  defp error_message(_reason), do: gettext("Failed to save")

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field}: #{inspect(messages)}" end)
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      title={gettext("Delivery zones")}
      subtitle={gettext("Delivery price for the site and Yandex Eda.")}
      back={~p"/staff/b/#{@current_branch}/delivery"}
    >
      <:actions :if={@can_edit}>
        <button
          type="submit"
          form="delivery-settings"
          data-staff-save="edit"
          class="staff-button staff-button-primary"
          phx-disable-with={gettext("Saving...")}
        >{gettext("Save")}</button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.form
        for={@timing_form}
        id="delivery-timing-form"
        phx-change="timing_change"
        phx-submit="save_timing"
        data-staff-dirty
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <.form_section
          id="delivery-time-section"
          title={gettext("Delivery time")}
          description={
            gettext(
              "Choose the time shown to customers. Kitchen details are configured in branch Order timing."
            )
          }
        >
          <div class="flex flex-wrap gap-5">
            <label class="flex cursor-pointer items-center gap-2">
              <input
                id="delivery-timing-fixed"
                type="radio"
                name="order_timing[mode]"
                value="fixed"
                checked={@timing_params["mode"] == "fixed"}
                data-slot="radio-group-item"
                class="size-4 accent-primary"
                disabled={not @can_edit}
              />
              {gettext("One delivery time")}
            </label>
            <label class="flex cursor-pointer items-center gap-2">
              <input
                id="delivery-timing-calculated"
                type="radio"
                name="order_timing[mode]"
                value="calculated"
                checked={@timing_params["mode"] == "calculated"}
                data-slot="radio-group-item"
                class="size-4 accent-primary"
                disabled={not @can_edit}
              />
              {gettext("Calculated time")}
            </label>
          </div>
          <div class="grid gap-4 sm:grid-cols-2">
            <.input
              field={@timing_form[:fixed_delivery_minutes]}
              type="number"
              min="1"
              max="600"
              label={gettext("Full delivery time, minutes")}
              disabled={not @can_edit}
            />
            <.input
              field={@timing_form[:travel_minutes]}
              type="number"
              min="1"
              max="600"
              label={gettext("Courier travel time, minutes")}
              disabled={not @can_edit}
            />
          </div>
          <p class="text-sm text-base-content/60">
            {gettext(
              "In calculated mode, courier time runs from the order being ready to handover. A zone may have its own courier time."
            )}
          </p>
        </.form_section>
        <div :if={@can_edit} class="flex justify-end">
          <button
            id="delivery-timing-save"
            type="submit"
            data-staff-save="edit"
            class="staff-button staff-button-primary"
            phx-disable-with={gettext("Saving...")}
          >{gettext("Save")}</button>
        </div>
      </.form>
      <.form
        for={@settings_form}
        id="delivery-settings"
        phx-change="mode"
        data-staff-dirty
        phx-submit="save_settings"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6 [&_fieldset]:min-w-0 [&_.staff-field-label]:whitespace-normal [&_.staff-label-text]:whitespace-normal"
      >
        <.form_section id="delivery-price-section" title={gettext("Settings")}>
          <div class="flex flex-wrap gap-2">
            <label
              :for={{value, label} <- mode_options()}
              class="flex cursor-pointer items-center gap-2"
            >
              <input
                type="radio"
                name="delivery[mode]"
                value={value}
                checked={to_string(@mode) == value}
                data-slot="radio-group-item"
                class="size-4 accent-primary"
                disabled={not @can_edit}
              />
              <span>{label}</span>
            </label>
          </div>

          <p :if={@manual_address and @mode == :zones} class="text-sm text-base-content/70">
            {gettext(
              "Manual addresses use the branch's flat delivery price. Your zones stay saved for map mode."
            )}
          </p>
          <div :if={@mode == :flat or @manual_address} class="space-y-2">
            <p class="text-sm text-base-content/60">
              {gettext(
                "One price for any address. Leave the price empty for free delivery, set «free from» for free delivery from a sum."
              )}
            </p>
            <.conditions form={@settings_form} disabled={not @can_edit} />
          </div>

          <div :if={@mode == :zones and not @manual_address} class="space-y-3">
            <p class="text-sm text-base-content/60">
              {gettext(
                "The price depends on the zone of the address. Draw the zones on the map below or add a zone by radius around the branch."
              )}
            </p>
            <.input
              field={@settings_form[:show_zones]}
              type="checkbox"
              label={gettext("Show the delivery zones to customers on the address map")}
              disabled={not @can_edit}
            />
            <.input
              field={@settings_form[:outside_zones]}
              type="checkbox"
              label={gettext("Deliver outside the zones")}
              disabled={not @can_edit}
            />
            <div :if={@outside_zones} class="space-y-2 pl-7">
              <p class="text-sm text-base-content/60">
                {gettext("Conditions for addresses outside every zone.")}
              </p>
              <.conditions form={@settings_form} disabled={not @can_edit} />
            </div>
            <p :if={not @outside_zones} class="text-sm text-base-content/60 pl-7">
              {gettext(
                "Addresses outside the zones are refused, the customer sees «Sorry, we do not deliver here»."
              )}
            </p>
          </div>

          <div
            :if={@mode == :zones and not @manual_address and not @address_map}
            role="alert"
            class="staff-alert staff-alert-warning text-sm"
          >
            <.icon name="hero-exclamation-triangle" class="size-5" />
            <span>
              {gettext(
                "Zones need DaData: without it the site has no address map, addresses have no point and delivery orders are refused."
              )}
            </span>
          </div>
        </.form_section>
      </.form>

      <section
        :if={@mode == :zones}
        id="delivery-zones"
        class="grid grid-cols-1 gap-4 xl:grid-cols-[minmax(0,1fr)_minmax(30rem,1fr)]"
      >
        <div class="space-y-2">
          <div
            id="delivery-zone-map"
            phx-hook="ZoneMap"
            phx-update="ignore"
            data-lat={@branch_point.lat}
            data-lng={@branch_point.lng}
            data-editable={to_string(@can_edit)}
            data-selected={@selected_id}
            data-zones={Jason.encode!(Enum.map(@zones, &zone_json/1))}
            class="h-[32rem] overflow-hidden rounded-box border border-base-300"
          />
          <p data-zone-map-fallback hidden role="status" class="text-xs text-base-content/70">
            {gettext("Map tiles are unavailable. You can still view and edit zone boundaries.")}
          </p>
          <p :if={@can_edit} class="text-xs text-base-content/60">
            {gettext(
              "Click a zone to edit its points: drag a point, drag a midpoint to add one, right click a point to delete it."
            )}
          </p>
        </div>

        <ZonePanel.panel
          zones={@zones}
          branch_point?={not is_nil(@branch_point.lat)}
          selected_id={@selected_id}
          form={@zone_form}
          can_edit={@can_edit}
        />
      </section>
    </div>
    """
  end

  defp mode_options,
    do: [{"flat", gettext("Without zones")}, {"zones", gettext("By zones on the map")}]

  attr :form, Phoenix.HTML.Form, required: true
  attr :disabled, :boolean, default: false
  attr :stacked, :boolean, default: false

  def conditions(assigns) do
    ~H"""
    <div class={["grid gap-3", not @stacked && "sm:grid-cols-3"]}>
      <.input
        field={@form[:min_order]}
        type="text"
        inputmode="decimal"
        value={Money.input(@form[:min_order].value)}
        label={gettext("Minimum order, ₽")}
        placeholder="0"
        disabled={@disabled}
      />
      <.input
        field={@form[:price]}
        type="text"
        inputmode="decimal"
        value={Money.input(@form[:price].value)}
        label={gettext("Delivery price, ₽")}
        placeholder="0"
        disabled={@disabled}
      />
      <.input
        field={@form[:free_from]}
        type="text"
        inputmode="decimal"
        value={Money.input(@form[:free_from].value)}
        label={gettext("Free from, ₽")}
        disabled={@disabled}
      />
    </div>
    """
  end
end
