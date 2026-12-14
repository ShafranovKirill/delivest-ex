defmodule DelivestWeb.Staff.OrderLive.Components.OrdersToolbar do
  use DelivestWeb, :html
  attr :selected, :map, required: true
  attr :reset_path, :string, required: true
  slot :inner_block, required: true

  def orders_toolbar(assigns) do
    ~H"""
    <div id="orders-filter" class="contents">
      <form
        id="orders-filter-form"
        phx-change="filter"
        phx-submit="filter"
        role="search"
        class="contents"
      >
        <div class="orders-search-field min-w-0">
          <label for="orders-search" class="sr-only">{gettext("Search")}</label>
          <.search_group>
            <input
              id="orders-search"
              type="search"
              name="search"
              value={@selected.search}
              placeholder={gettext("Number, phone, name or address")}
              phx-debounce="350"
              class="staff-input staff-input-sm w-full"
            />
          </.search_group>
        </div>
        <div class="orders-period-field min-w-0">
          <label for="orders-period" class="sr-only">{gettext("Period")}</label>
          <.select_control id="orders-period">
            <select id="orders-period" name="period" class="staff-select staff-select-sm w-full">
              <option
                :for={{value, label} <- periods()}
                value={value}
                selected={@selected.period == value}
              >
                {label}
              </option>
            </select>
          </.select_control>
          <details
            :if={@selected.period == "custom"}
            id="orders-custom-period"
            name="orders-toolbar-menu"
            class="orders-custom-period"
            open={@selected.date_from == "" or @selected.date_to == ""}
            data-incomplete-range={to_string(@selected.date_from == "" or @selected.date_to == "")}
            phx-hook=".OrderDateRange"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary
              class="orders-date-trigger staff-button staff-button-sm staff-button-outline"
              aria-label={gettext("Period")}
              title={gettext("Period")}
            >
              <.icon name="hero-calendar-days" class="size-4 shrink-0" />
              <span class="orders-date-label sr-only">{gettext("From")} — {gettext("To")}</span>
            </summary>
            <div class="orders-date-panel rounded-box border border-base-300 bg-base-100 p-3 shadow-lg">
              <div class="orders-date-range flex min-w-0 items-center gap-1">
                <label for="orders-date-from" class="sr-only">{gettext("From")}</label>
                <input
                  id="orders-date-from"
                  type="date"
                  data-range-date
                  name="date_from"
                  value={@selected.date_from}
                  class="staff-input staff-input-sm min-w-0 w-32"
                />
                <span class="text-base-content/40">—</span>
                <label for="orders-date-to" class="sr-only">{gettext("To")}</label>
                <input
                  id="orders-date-to"
                  type="date"
                  data-range-date
                  name="date_to"
                  value={@selected.date_to}
                  class="staff-input staff-input-sm min-w-0 w-32"
                />
                <.calendar_control id="orders-range-calendar" fields={["date_from", "date_to"]} />
              </div>
            </div>
          </details>
        </div>
        <input :if={@selected.sold} type="hidden" name="sold" value="true" />
        {render_slot(@inner_block)}
        <details
          id="orders-extra-filters"
          name="orders-toolbar-menu"
          class="orders-extra-filters"
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary
            class="staff-button staff-button-sm staff-button-outline"
            aria-label={gettext("Filters")}
            title={gettext("Filters")}
          >
            <.icon name="hero-funnel" class="size-4 shrink-0" />
            <span class="orders-filter-label">{gettext("Filters")}</span>
            <span
              :if={
                @selected.problem or @selected.receiving != "" or @selected.payment != "" or
                  @selected.source != "" or @selected.hour != nil
              }
              class="size-1.5 rounded-full bg-primary"
              aria-hidden="true"
            />
          </summary>
          <div class="orders-filter-panel rounded-box border border-base-300 bg-base-100 p-3 shadow-lg">
            <div class="orders-filter-fields grid gap-2">
              <label for="orders-hour" class="text-xs font-medium">{gettext("Hour")}</label>
              <.select_control id="orders-hour">
                <select id="orders-hour" name="hour" class="staff-select staff-select-sm w-full">
                  <option value="">{gettext("All")}</option>
                  <option :for={hour <- 0..23} value={hour} selected={@selected.hour == hour}>
                    {String.pad_leading(to_string(hour), 2, "0")}:00
                  </option>
                </select>
              </.select_control>
              <label for="orders-receiving" class="sr-only">{gettext("Receiving")}</label>
              <.select_control id="orders-receiving">
                <select
                  id="orders-receiving"
                  name="receiving"
                  class="staff-select staff-select-sm w-full"
                >
                  <option value="">{gettext("All receiving types")}</option>
                  <option value="dine_in" selected={@selected.receiving == "dine_in"}>
                    {gettext("Dine in")}
                  </option>
                  <option value="delivery" selected={@selected.receiving == "delivery"}>
                    {gettext("Delivery")}
                  </option>
                  <option value="pickup" selected={@selected.receiving == "pickup"}>
                    {gettext("Pickup")}
                  </option>
                </select>
              </.select_control>
              <label for="orders-payment" class="sr-only">{gettext("Payment")}</label>
              <.select_control id="orders-payment">
                <select
                  id="orders-payment"
                  name="payment"
                  class="staff-select staff-select-sm w-full"
                >
                  <option value="">{gettext("All payment methods")}</option>
                  <option value="cash" selected={@selected.payment == "cash"}>
                    {gettext("Cash")}
                  </option>
                  <option value="card_offline" selected={@selected.payment == "card_offline"}>
                    {gettext("Card")}
                  </option>
                  <option value="online" selected={@selected.payment == "online"}>
                    {gettext("Online")}
                  </option>
                </select>
              </.select_control>
              <label for="orders-source" class="sr-only">{gettext("Source")}</label>
              <.select_control id="orders-source">
                <select
                  id="orders-source"
                  name="source"
                  class="staff-select staff-select-sm w-full"
                >
                  <option value="">{gettext("All sources")}</option>
                  <option
                    :for={source <- Delivest.Oms.OrderSource.all()}
                    value={source}
                    selected={@selected.source == source}
                  >
                    {source_label(source)}
                  </option>
                </select>
              </.select_control>
              <label class="staff-field-label cursor-pointer gap-1.5 whitespace-nowrap py-0">
                <input type="hidden" name="problem" value="false" />
                <input
                  id="orders-problem"
                  type="checkbox"
                  name="problem"
                  value="true"
                  checked={@selected.problem}
                  class="staff-checkbox staff-checkbox-sm"
                />
                <span class="text-sm">{gettext("Needs attention")}</span>
              </label>
              <button type="submit" class="staff-button staff-button-sm staff-button-outline">{gettext(
                "Apply"
              )}</button>
              <.link
                :if={
                  @selected.period != "today" or @selected.problem or @selected.receiving != "" or
                    @selected.payment != "" or @selected.source != "" or @selected.search != "" or
                    @selected.status != "" or @selected.sort != "urgency" or
                    @selected.hour != nil or @selected.sold
                }
                patch={@reset_path}
                class="staff-button staff-button-sm staff-button-ghost"
              >{gettext("Reset")}</.link>
            </div>
          </div>
        </details>
      </form>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".OrderDateRange">
      export default {
        mounted() {
          if (this.el.dataset.incompleteRange === "true") this.el.open = true
        }
      }
    </script>
    """
  end

  defp periods do
    [
      {"active", gettext("Active orders")},
      {"today", gettext("Today")},
      {"tomorrow", gettext("Tomorrow")},
      {"yesterday", gettext("Yesterday")},
      {"week", gettext("Week")},
      {"month", gettext("Month")},
      {"all", gettext("All")},
      {"custom", gettext("Custom")}
    ]
  end

  defp source_label("app"), do: gettext("App")
  defp source_label("staff"), do: gettext("Admin")
  defp source_label("pos"), do: gettext("POS")
  defp source_label(source), do: Delivest.Integrations.Channels.name(source)
end
