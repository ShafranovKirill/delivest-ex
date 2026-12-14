defmodule DelivestWeb.Staff.DeliveryLive.ZonePanel do
  use DelivestWeb, :html

  alias Delivest.Money
  alias Delivest.Delivery.Conditions
  alias DelivestWeb.Staff.DeliveryLive.ZoneFields

  attr :zones, :list, required: true
  attr :selected_id, :string, default: nil
  attr :form, :any, default: nil
  attr :can_edit, :boolean, required: true
  attr :branch_point?, :boolean, default: false

  def panel(assigns) do
    ~H"""
    <div class="space-y-4">
      <button
        :if={@can_edit}
        id="delivery-draw-zone"
        type="button"
        class="staff-button staff-button-primary w-full"
        phx-click="draw_zone"
      >
        <.icon name="hero-pencil-square" class="size-4" />
        {gettext("Draw a zone")}
      </button>
      <p :if={@can_edit} class="text-xs text-base-content/60">
        {gettext("Click the map to put the points, click the first point to close the zone.")}
      </p>

      <form
        :if={@can_edit}
        id="delivery-radius-zone"
        data-staff-dirty
        phx-submit="add_radius_zone"
        class="flex items-end gap-2 max-[360px]:flex-col max-[360px]:items-stretch"
      >
        <label class="min-w-0 flex-1">
          <span class="staff-field-label mb-1 whitespace-normal text-sm">{gettext(
            "Radius around the branch, km"
          )}</span>
          <input
            type="number"
            name="radius"
            min="0.1"
            max="100"
            step="0.1"
            placeholder="5"
            required
            class="staff-input w-full"
            disabled={not @branch_point?}
          />
        </label>
        <button type="submit" class="staff-button" disabled={not @branch_point?}>
          <.icon name="hero-plus" class="size-4" />
          {gettext("Add")}
        </button>
      </form>
      <p :if={@can_edit and not @branch_point?} class="text-xs text-warning">
        {gettext("Set the branch address on the map first, the radius is counted from it")}
      </p>

      <.empty_state
        :if={@zones == []}
        class="py-3"
        title={gettext("No zones yet, every delivery address is refused")}
      />

      <p :if={@zones != []} class="text-xs text-base-content/60">
        {gettext(
          "Higher zones have priority where zones overlap. Drag to reorder or use the arrow buttons."
        )}
      </p>

      <.table
        :if={@zones != []}
        id="delivery-zones-list"
        rows={Enum.with_index(@zones)}
        body_hook={if @can_edit, do: "SortableZones"}
        row_id={fn {zone, _} -> "delivery-zone-row-#{zone.id}" end}
        row_attrs={fn {zone, _} -> %{"data-id" => zone.id} end}
      >
        <:col :let={{_, index}} label={gettext("Priority")}>
          <span class="inline-flex items-center gap-1 tabular-nums">
            <span
              :if={@can_edit}
              class="drag-handle cursor-grab text-base-content/70"
              aria-label={gettext("Drag to reorder")}
            >
              <.icon name="hero-bars-3" class="size-4" />
            </span>
            {index + 1}
          </span>
        </:col>
        <:col :let={{zone, _}} label={gettext("Name")}>
          <button
            id={"delivery-zone-#{zone.id}"}
            type="button"
            phx-click="select_zone"
            phx-value-id={zone.id}
            aria-pressed={to_string(zone.id == @selected_id)}
            class={[
              "inline-flex min-w-0 items-center gap-2 rounded-md px-2 py-1 text-left font-medium outline-offset-2 transition-colors",
              zone.id == @selected_id && "bg-base-200",
              zone.id != @selected_id && "hover:bg-base-200",
              not zone.enabled && "text-base-content/70"
            ]}
          >
            <span class="size-3 shrink-0 rounded-full" style={"background: #{zone.color}"} />
            <span class="whitespace-normal break-words">{zone.name}</span>
          </button>
        </:col>
        <:col :let={{zone, _}} label={gettext("Time")}>
          {if zone.delivery_minutes,
            do: gettext("%{count} min", count: zone.delivery_minutes),
            else: "—"}
        </:col>
        <:col :let={{zone, _}} label={gettext("Delivery price")}>
          <span class="whitespace-normal">{summary(zone)}</span>
        </:col>
        <:action :let={{zone, index}}>
          <div :if={@can_edit} class="flex items-center gap-1">
            <button
              id={"delivery-zone-up-#{zone.id}"}
              type="button"
              phx-click="move_zone"
              phx-value-id={zone.id}
              phx-value-direction="up"
              disabled={index == 0}
              aria-label={gettext("Move zone up")}
              class="staff-button staff-button-ghost staff-button-xs"
            ><.icon name="hero-chevron-up" class="size-3" /></button>
            <button
              id={"delivery-zone-down-#{zone.id}"}
              type="button"
              phx-click="move_zone"
              phx-value-id={zone.id}
              phx-value-direction="down"
              disabled={index == length(@zones) - 1}
              aria-label={gettext("Move zone down")}
              class="staff-button staff-button-ghost staff-button-xs"
            ><.icon name="hero-chevron-down" class="size-3" /></button>
          </div>
        </:action>
      </.table>

      <.form
        :if={@form}
        for={@form}
        id="delivery-zone-form"
        data-staff-dirty="save"
        phx-submit="save_zone"
        class="space-y-3 rounded-box border border-base-300 bg-base-100 p-4"
      >
        <div class="space-y-3">
          <.input field={@form[:name]} type="text" label={gettext("Name")} disabled={not @can_edit} />
          <.input
            field={@form[:color]}
            type="color"
            label={gettext("Color")}
            disabled={not @can_edit}
          />
        </div>
        <.input
          :if={@form[:radius_km].value}
          field={@form[:radius_km]}
          type="number"
          min="0.1"
          max="100"
          step="0.1"
          label={gettext("Radius around the branch, km")}
          disabled={not @can_edit}
        />
        <.input
          field={@form[:enabled]}
          type="checkbox"
          label={gettext("Delivers")}
          disabled={not @can_edit}
        />
        <ZoneFields.conditions form={@form} disabled={not @can_edit} stacked />
        <.input
          field={@form[:delivery_minutes]}
          type="number"
          min="1"
          label={gettext("Courier travel time for this zone, minutes")}
          disabled={not @can_edit}
        />
        <div :if={@can_edit} class="flex justify-between gap-2">
          <button
            type="button"
            class="staff-button staff-button-ghost staff-button-sm text-error"
            phx-click="delete_zone"
            phx-value-id={@selected_id}
            data-confirm={gettext("Delete the zone?")}
          >
            <.icon name="hero-trash" class="size-4" />
            {gettext("Delete")}
          </button>
          <button
            type="submit"
            class="staff-button staff-button-primary staff-button-sm"
            phx-disable-with={gettext("Saving...")}
          >
            {gettext("Save")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  defp summary(zone) do
    conditions = Conditions.from_thresholds(zone.thresholds)

    [
      price(conditions["price"]),
      conditions["min_order"] &&
        gettext("from %{sum}", sum: Money.format(conditions["min_order"])),
      conditions["free_from"] &&
        gettext("Free from %{sum}", sum: Money.format(conditions["free_from"]))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp price(price) when price in [nil, 0], do: gettext("free")
  defp price(price), do: Money.format(price)
end
