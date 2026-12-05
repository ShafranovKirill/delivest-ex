defmodule DelivestWeb.Staff.MarketingLive.PolicyReport do
  use DelivestWeb, :html

  alias DelivestWeb.Staff.Formatters

  attr :branches, :list, required: true
  attr :compare_ids, :list, required: true
  attr :comparison, :any, required: true
  attr :comparison_after, :any, required: true
  attr :comparison_policies, :list, required: true
  attr :report, :any, required: true
  attr :report_form, Phoenix.HTML.Form, required: true

  def panel(assigns) do
    ~H"""
    <div
      id="marketing-report-panel"
      class="rounded-2xl border border-base-300 bg-base-100 text-base-content p-6 shadow-sm"
    >
      <h3 class="text-lg font-semibold">{gettext("Report")}</h3>
      <.form
        for={@report_form}
        id="marketing-report-form"
        phx-change="change_report"
        phx-submit="report"
        class="mt-3 grid gap-3 sm:grid-cols-4"
      >
        <.input field={@report_form[:from]} type="date" calendar={false} label={gettext("From")} />
        <.input field={@report_form[:to]} type="date" calendar={false} label={gettext("To")} />
        <.calendar_control
          id="marketing-report-calendar"
          fields={[@report_form[:from].name, @report_form[:to].name]}
        />
        <.input
          field={@report_form[:branch_id]}
          type="select"
          label={gettext("Branch")}
          options={[{gettext("All branches"), ""} | Enum.map(@branches, &{&1.name, &1.id})]}
        />
        <button
          id="marketing-report"
          class="staff-button staff-button-outline self-end"
        >{gettext("Show")}</button>
      </.form>
      <button
        id="marketing-report-recalculate-now"
        type="button"
        phx-click="recalculate_report"
        phx-disable-with={gettext("Starting…")}
        class="staff-button staff-button-outline staff-button-sm mt-3"
      >{if @report && @report.status == :pending,
        do: gettext("Check calculation"),
        else: gettext("Calculate now")}</button>
      <p
        :if={@report && @report.status == :pending}
        id="marketing-report-pending"
        class="mt-4 rounded-xl bg-primary/10 p-4 text-sm"
      >
        {gettext("The report is being calculated.")}
      </p>
      <div
        :if={@report && @report.status == :ready}
        id="marketing-report-result"
        class="mt-4 space-y-5"
      >
        <p class="text-xs text-base-content/60">
          {gettext("Snapshot as of %{time}", time: @report.as_of)}
        </p>
        <div class="grid gap-3 sm:grid-cols-3">
          <p>{gettext("Issues: %{value}", value: @report.data["issued"])}</p><p>
            {gettext("Exclusions: %{value}", value: @report.data["excluded"])}
          </p>
          <p>{gettext("Linked orders: %{value}", value: @report.data["linked_orders"])}</p>
          <p>{gettext("Web orders: %{value}", value: @report.data["linked_web_orders"])}</p>
          <p>
            {gettext("Android orders: %{value}", value: @report.data["linked_android_orders"])}
          </p>
          <p>
            {gettext("Platform unknown: %{value}", value: @report.data["linked_unknown_orders"])}
          </p>
          <p>
            {gettext("Control assigned: %{value}",
              value: get_in(@report.data, ["experiment", "control", "assigned"])
            )}
          </p>
          <p>
            {gettext("Treatment assigned: %{value}",
              value: get_in(@report.data, ["experiment", "treatment", "assigned"])
            )}
          </p>
          <p>
            {gettext("Control buyers: %{value}",
              value: get_in(@report.data, ["experiment", "control", "buyers"])
            )}
          </p>
          <p>
            {gettext("Treatment buyers: %{value}",
              value: get_in(@report.data, ["experiment", "treatment", "buyers"])
            )}
          </p>
          <p>
            {gettext("Control conversion: %{value}%",
              value:
                round(
                  100 * (get_in(@report.data, ["experiment", "control", "conversion_share"]) || 0)
                )
            )}
          </p>
          <p>
            {gettext("Treatment conversion: %{value}%",
              value:
                round(
                  100 *
                    (get_in(@report.data, ["experiment", "treatment", "conversion_share"]) || 0)
                )
            )}
          </p>
          <p>
            {gettext("Control net revenue per guest: %{value}",
              value:
                Formatters.money(
                  get_in(@report.data, ["experiment", "control", "net_revenue_per_assigned"]) || 0
                )
            )}
          </p>
          <p>
            {gettext("Treatment net revenue per guest: %{value}",
              value:
                Formatters.money(
                  get_in(@report.data, ["experiment", "treatment", "net_revenue_per_assigned"]) ||
                    0
                )
            )}
          </p>
          <p>
            {gettext("Net revenue difference per assigned guest: %{value}",
              value:
                Formatters.money(
                  get_in(@report.data, ["experiment", "net_revenue_difference_per_assigned"]) || 0
                )
            )}
          </p>
          <p :if={get_in(@report.data, ["experiment", "uncertain"])}>
            {gettext("Small sample: the effect is uncertain")}
          </p>
          <p>
            {gettext("Returning customers: %{value}", value: @report.data["returned_clients"])}
          </p>
          <p>
            {gettext("Net revenue after refunds: %{value}",
              value: Formatters.money(@report.data["linked_net_revenue"])
            )}
          </p>
          <p>
            {gettext("Redeemed promo codes: %{value}", value: @report.data["promo_redemptions"])}
          </p>
          <p>
            {gettext("Recorded discount: %{value}",
              value: Formatters.money(@report.data["recorded_promo_discount"])
            )}
          </p>
          <p>{gettext("Points issued: %{value}", value: @report.data["bonus_points_issued"])}</p>
          <p>{gettext("Points spent: unknown (spending is not linked to this reward)")}</p>
          <p>{gettext("Clicks: %{value}", value: @report.data["clicked_notices"])}</p>
          <p>{gettext("On-site cards: %{value}", value: @report.data["in_app_available"])}</p>
          <p>
            {gettext("Push accepted by transport: %{value}",
              value: @report.data["push_provider_accepted"]
            )}
          </p>
          <p>{gettext("Push outcome unknown: %{value}", value: @report.data["push_unknown"])}</p>
          <p>{gettext("Push skipped: %{value}", value: @report.data["push_skipped"])}</p>
          <p>
            {gettext("Android push accepted by provider: %{value}",
              value: @report.data["native_push_provider_accepted"]
            )}
          </p>
          <p>
            {gettext("Android push outcome unknown: %{value}",
              value: @report.data["native_push_unknown"]
            )}
          </p>
          <p>
            {gettext("Android push skipped: %{value}",
              value: @report.data["native_push_skipped"]
            )}
          </p>
          <p>{gettext("SMS unavailable: %{value}", value: @report.data["sms_unavailable"])}</p>
        </div>
        <.table id="marketing-report-daily" rows={@report.data["series"] || []}>
          <:col :let={day} label={gettext("Date")}>{day["day"]}</:col>
          <:col :let={day} label={gettext("Issues")} numeric>{day["issued"]}</:col>
          <:col :let={day} label={gettext("Orders")} numeric>{day["linked_orders"]}</:col>
          <:col :let={day} label={gettext("Revenue")} numeric>
            {Formatters.money(day["linked_net_revenue"])}
          </:col>
        </.table>
      </div>
      <div id="marketing-compare" class="mt-6 border-t pt-4">
        <h4 class="font-medium">{gettext("Compare policies")}</h4>
        <p class="text-xs text-base-content/60">
          {gettext("Select up to 10 policies. The current policy is included.")}
        </p>
        <div class="mt-2 flex flex-wrap gap-2">
          <button
            :for={other <- @comparison_policies}
            type="button"
            phx-click="toggle_compare"
            phx-value-id={other.id}
            class={[
              "rounded-full border px-3 py-1 text-sm",
              other.id in @compare_ids && "border-primary bg-primary/10"
            ]}
          >
            {other.name}
          </button>
        </div>
        <button
          :if={@comparison_after}
          id="marketing-more-comparison-policies"
          type="button"
          phx-click="more_comparison_policies"
          class="staff-button staff-button-outline mt-3"
        >{gettext("More policies")}</button>
        <button
          id="marketing-compare-run"
          type="button"
          phx-click="compare"
          phx-disable-with={gettext("Starting…")}
          class="staff-button staff-button-outline mt-3"
        >{gettext("Compare")}</button>
        <p
          :if={@comparison && @comparison.status == :pending}
          id="marketing-compare-pending"
          class="mt-3 text-sm"
        >
          {gettext("The comparison is being calculated.")}
        </p>
        <div
          :if={@comparison && @comparison.status == :ready}
          id="marketing-compare-result"
          class="mt-3 space-y-3 text-sm"
        >
          <p>
            {gettext("Snapshot as of %{time}. Shared orders are counted once.",
              time: @comparison.as_of
            )}
          </p>
          <p>
            {gettext("Linked orders: %{orders} · net revenue after refunds: %{revenue}",
              orders: @comparison.data["linked_orders"],
              revenue: Formatters.money(@comparison.data["linked_net_revenue"])
            )}
          </p>
          <.table id="marketing-compare-daily" rows={@comparison.data["series"] || []}>
            <:col :let={day} label={gettext("Date")}>{day["day"]}</:col>
            <:col :let={day} label={gettext("Orders")} numeric>{day["linked_orders"]}</:col>
            <:col :let={day} label={gettext("Revenue")} numeric>
              {Formatters.money(day["linked_net_revenue"])}
            </:col>
          </.table>
          <h5 class="font-medium">{gettext("Return branch")}</h5>
          <.table id="marketing-compare-branches" rows={@comparison.data["return_branches"] || []}>
            <:col :let={branch} label={gettext("Branch")}>
              {branch_label(@branches, branch["branch_id"])}
            </:col>
            <:col :let={branch} label={gettext("Orders")} numeric>{branch["linked_orders"]}</:col>
            <:col :let={branch} label={gettext("Revenue")} numeric>
              {Formatters.money(branch["linked_net_revenue"])}
            </:col>
          </.table>
        </div>
      </div>
      <p class="mt-3 text-xs text-base-content/60">
        {gettext(
          "Orders in the observation window are associated with the reward; this does not prove additional sales. Delivery without provider confirmation has an unknown outcome."
        )}
      </p>
    </div>
    """
  end

  defp branch_label(branches, id) do
    Enum.find_value(branches, gettext("Branch unavailable"), fn branch ->
      branch.id == id && branch.name
    end)
  end
end
