defmodule DelivestWeb.Staff.IntegrationLive.YandexEdaReconciliation do
  use DelivestWeb, :html

  import DelivestWeb.Staff.FoundationComponents, only: [state_notice: 1]

  alias Delivest.Money
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :branch, :map, required: true
  attr :date, Date, required: true
  attr :result, :any, default: nil

  def reconciliation(assigns) do
    ~H"""
    <section
      id="yandex-eda-reconciliation"
      class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
    >
      <div>
        <h2 class="font-bold">{gettext("Orders reconciliation")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext(
            "Compares the Yandex Eda order history of the day with our orders and shows only the differences."
          )}
        </p>
      </div>

      <form id="yandex-eda-reconcile" phx-submit="reconcile" class="flex items-end gap-3">
        <.input
          id="yandex-eda-reconciliation-date"
          name="date"
          type="date"
          label={gettext("Day")}
          value={Date.to_iso8601(@date)}
        />
        <button type="submit" class="staff-button" phx-disable-with={gettext("Loading...")}>
          <.icon name="hero-arrows-right-left" class="size-4" />
          {gettext("Reconcile")}
        </button>
      </form>

      <.async_result :let={result} :if={@result} assign={@result}>
        <:loading>
          <.state_notice
            id="yandex-eda-reconciliation-loading"
            title={gettext("Loading...")}
            kind={:loading}
          />
        </:loading>
        <:failed>
          <.state_notice
            id="yandex-eda-reconciliation-error"
            title={gettext("Yandex did not return the order history")}
            kind={:error}
          />
        </:failed>

        <p id="yandex-eda-reconciliation-summary" class="text-sm">
          {gettext("Orders in Yandex: %{total}, differences: %{problems}",
            total: result.total,
            problems: length(result.problems)
          )}
        </p>

        <.table
          :if={result.problems != []}
          id="yandex-eda-reconciliation-rows"
          rows={result.problems}
          row_id={&"yandex-eda-reconciliation-#{&1.eats_id}"}
        >
          <:col :let={row} label={gettext("Order in Yandex")}><code>{row.eats_id}</code></:col>
          <:col :let={row} label={gettext("Order")}>
            <.link
              :if={row.order}
              navigate={~p"/staff/b/#{@branch}/orders/#{row.order.id}"}
              class="staff-link staff-link-primary"
            >#{row.order.number}</.link>
          </:col>
          <:col :let={row} label={gettext("Status")}>
            <span class="staff-badge staff-badge-sm staff-badge-warning">{problem_label(row.problem)}</span>
          </:col>
          <:col :let={row} label={gettext("Details")}>
            <div class="space-y-1 text-base-content/70">
              <p :if={row.remote}>
                {remote_status(row.remote["status"])} · {OrderHelpers.money(items_cost(row.remote))}
              </p>
              <p :if={row.order}>{gettext("ours")}: {OrderHelpers.status_label(row.order.status)}</p>
              <p :if={row.cancel_reason}>{gettext("Reason")}: {row.cancel_reason}</p>
              <p :if={row.cost_diff} class="text-error">
                {gettext("Items cost differs by %{amount}", amount: OrderHelpers.money(row.cost_diff))}
              </p>
            </div>
          </:col>
        </.table>
      </.async_result>
    </section>
    """
  end

  defp items_cost(%{"items_cost" => cost}) when is_number(cost), do: Money.from_rubles(cost)
  defp items_cost(_remote), do: nil

  defp problem_label(:missing), do: gettext("No such order here")
  defp problem_label(:not_in_yandex), do: gettext("Not in Yandex history")
  defp problem_label(:cancelled_in_yandex), do: gettext("Cancelled in Yandex, not here")
  defp problem_label(:cancelled_here), do: gettext("Delivered in Yandex, cancelled here")

  defp remote_status("NEW"), do: gettext("In progress in Yandex")
  defp remote_status("DELIVERED"), do: gettext("Delivered in Yandex")
  defp remote_status("CANCELLED"), do: gettext("Cancelled in Yandex")
  defp remote_status(_status), do: gettext("Status unknown")
end
