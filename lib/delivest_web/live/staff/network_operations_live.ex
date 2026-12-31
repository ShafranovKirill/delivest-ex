defmodule DelivestWeb.Staff.NetworkOperationsLive do
  use DelivestWeb, :live_view

  require Logger

  alias Delivest.{Analytics, Identity, LocalTime}
  alias Delivest.Analytics.NetworkOperations
  import DelivestWeb.Staff.StatsComponents, only: [stat_card: 1]

  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  on_mount {DelivestWeb.Hooks.Permission, "franchise.read"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       report: nil,
       loading: false,
       error: nil,
       form_error: nil,
       page_title: gettext("Network overview"),
       current_branch: nil,
       branches: %{},
       report_request: nil
     )
     |> attach_hook(:network_operations_permissions, :handle_info, &recheck_permissions/2)}
  end

  defp recheck_permissions(event, socket)
       when event in [:role_updated, :staff_updated, :features_changed] do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    if Identity.can_view_franchise?(staff) do
      {:cont, socket |> assign(current_staff: staff) |> load()}
    else
      {:halt, clear_revoked_report(socket)}
    end
  end

  defp recheck_permissions(_, socket), do: {:cont, socket}

  @impl true
  def handle_params(params, url, socket) do
    path = URI.parse(url).path

    query =
      params
      |> Map.take(~w(period from to page page_size))
      |> Enum.filter(fn {_key, value} -> is_binary(value) end)
      |> Map.new()
      |> then(fn query ->
        if Map.has_key?(query, "page_size") do
          Map.update!(query, "page_size", &to_string(DelivestWeb.Staff.PaginationPolicy.size(&1)))
        else
          query
        end
      end)
      |> then(fn query ->
        if Map.has_key?(query, "page") do
          Map.update!(
            query,
            "page",
            &to_string(DelivestWeb.Staff.PaginationPolicy.page(&1, nil, 20))
          )
        else
          query
        end
      end)

    if params != query do
      suffix = if query == %{}, do: "", else: "?" <> Plug.Conn.Query.encode(query)
      {:noreply, redirect(socket, to: path <> suffix)}
    else
      preset = if params["period"] in Analytics.presets(), do: params["period"], else: "month"

      {period, form_error} =
        if preset == "custom" do
          case Analytics.validate_custom_period(params["from"], params["to"]) do
            {:ok, period} ->
              {period, nil}

            _ ->
              {Analytics.resolve_period("today"),
               gettext("Choose a valid period of up to 366 days")}
          end
        else
          {Analytics.resolve_period(preset), nil}
        end

      socket =
        socket
        |> assign(
          page_title: title(socket.assigns.live_action),
          current_branch: nil,
          report_kind: Atom.to_string(socket.assigns.live_action),
          period: period,
          preset: preset,
          form_error: form_error,
          query: query,
          period_form:
            to_form(
              %{
                "period" => preset,
                "from" => Date.to_iso8601(elem(period, 0)),
                "to" => Date.to_iso8601(elem(period, 1))
              },
              as: :period
            )
        )

      {:noreply,
       if(form_error,
         do: socket |> cancel_report() |> assign(report: nil, loading: false),
         else: load(socket)
       )}
    end
  end

  @impl true
  def handle_event("filter", %{"period" => attrs}, socket) do
    params =
      if attrs["period"] == "custom",
        do: Map.take(attrs, ~w(period from to)),
        else: %{"period" => attrs["period"]}

    {:noreply, push_patch(socket, to: report_path(socket.assigns.report_kind, params))}
  end

  def handle_event("retry", _, socket), do: {:noreply, load(socket)}

  def handle_event("update_page_size", %{"page_size" => size}, socket)
      when size in ~w(20 50 100) do
    query = socket.assigns.query |> Map.put("page_size", size) |> Map.put("page", "1")
    {:noreply, push_patch(socket, to: report_path(socket.assigns.report_kind, query))}
  end

  defp load(socket) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    if Identity.can_view_franchise?(staff) do
      socket =
        socket
        |> cancel_report()
        |> assign(current_staff: staff, report: nil, error: nil, loading: true)

      request = {:network_report, make_ref()}
      socket = assign(socket, :report_request, request)

      kind = socket.assigns.report_kind
      period = socket.assigns.period
      query = socket.assigns.query

      if connected?(socket) do
        start_async(socket, request, fn ->
          result = NetworkOperations.read(staff, kind, period, query)
          branches = Identity.list_franchise_branches() |> Map.new(&{&1.id, &1.name})
          {result, branches}
        end)
      else
        socket
      end
    else
      clear_revoked_report(socket)
    end
  end

  @impl true
  def handle_async(request, result, socket) do
    if request == socket.assigns.report_request do
      handle_report_result(result, socket)
    else
      {:noreply, socket}
    end
  end

  defp handle_report_result({:ok, {{:ok, report}, branches}}, socket) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    if Identity.can_view_franchise?(staff) do
      socket =
        assign(socket,
          current_staff: staff,
          report: report,
          branches: branches,
          error: nil,
          loading: false,
          report_request: nil
        )

      query =
        Enum.reduce([{"page", :page}, {"page_size", :page_size}], socket.assigns.query, fn {key,
                                                                                            field},
                                                                                           query ->
          if Map.has_key?(report, field) and Map.has_key?(query, key) and
               query[key] != to_string(Map.fetch!(report, field)) do
            Map.put(query, key, to_string(Map.fetch!(report, field)))
          else
            query
          end
        end)

      if query != socket.assigns.query do
        {:noreply, push_patch(socket, to: report_path(socket.assigns.report_kind, query))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, clear_revoked_report(socket)}
    end
  end

  defp handle_report_result({:ok, {error, _branches}}, socket) do
    if Identity.can_view_franchise?(Identity.fresh_staff(socket.assigns.current_staff)) do
      Logger.warning("Network operations report failed: #{inspect(error)}")
      {:noreply, report_error(socket)}
    else
      {:noreply, clear_revoked_report(socket)}
    end
  end

  defp handle_report_result({:exit, reason}, socket) do
    if Identity.can_view_franchise?(Identity.fresh_staff(socket.assigns.current_staff)) do
      Logger.error("Network operations report crashed: #{inspect(reason)}")
      {:noreply, report_error(socket)}
    else
      {:noreply, clear_revoked_report(socket)}
    end
  end

  defp report_error(socket) do
    assign(socket,
      report: nil,
      loading: false,
      report_request: nil,
      error: gettext("The report is temporarily unavailable")
    )
  end

  defp clear_revoked_report(socket) do
    socket
    |> cancel_report()
    |> assign(report: nil, branches: %{}, error: nil, loading: false)
    |> redirect(to: ~p"/staff")
  end

  defp cancel_report(socket) do
    socket =
      if socket.assigns[:report_request],
        do: cancel_async(socket, socket.assigns.report_request),
        else: socket

    assign(socket, :report_request, nil)
  end

  defp title(:money), do: gettext("Money")
  defp title(:payments), do: gettext("Payments")
  defp title(:refunds), do: gettext("Refunds")
  defp title(:receipts), do: gettext("Receipts")
  defp title(:delivery), do: gettext("Delivery")
  defp title(:promotions), do: gettext("Promotions")
  defp title(:loyalty), do: gettext("Loyalty")

  defp report_path(report, query) do
    suffix = if query == %{}, do: "", else: "?" <> Plug.Conn.Query.encode(query)
    "/staff/network/" <> report <> suffix
  end

  defp branch_name(_assigns, nil), do: gettext("Shared operation")
  defp branch_name(assigns, id), do: assigns.branches[id] || "—"
  defp money(value), do: OrderHelpers.money(value || 0)
  defp preset_label("today"), do: gettext("Today")
  defp preset_label("yesterday"), do: gettext("Yesterday")
  defp preset_label("week"), do: gettext("Last 7 days")
  defp preset_label("month"), do: gettext("Last 30 days")
  defp preset_label("this_month"), do: gettext("This month")
  defp preset_label("custom"), do: gettext("Custom")
  defp label(:authorized), do: gettext("Authorized")
  defp label(:cancelled), do: gettext("Cancelled")
  defp label(:sbp), do: gettext("SBP")
  defp label(:certificate), do: gettext("Certificate")
  defp label(:aggregator), do: gettext("Aggregator")
  defp label(:sell), do: gettext("Sale receipt")
  defp label(:sell_refund), do: gettext("Refund receipt")
  defp label(:sell_correction), do: gettext("Correction receipt")
  defp label(:wait), do: gettext("Processing")
  defp label(:done), do: gettext("Issued")
  defp label(:fail), do: gettext("Failed")
  defp label(:accrual_reversal), do: gettext("Accrual reversal")
  defp label(:expire), do: gettext("Expired")
  defp label(:adjust), do: gettext("Adjustment")
  defp label(:redeem), do: gettext("Redemption")
  defp label(:refund), do: gettext("Refund")
  defp label(:paid), do: gettext("Paid")
  defp label(:succeeded), do: gettext("Succeeded")
  defp label(:pending), do: gettext("Pending")
  defp label(:failed), do: gettext("Failed")
  defp label(:declined), do: gettext("Declined")
  defp label(:refunded), do: gettext("Refunded")
  defp label(:card), do: gettext("Card")
  defp label(:cash), do: gettext("Cash")
  defp label(:online), do: gettext("Online")
  defp label(:credit), do: gettext("Credit")
  defp label(:debit), do: gettext("Debit")
  defp label(:accrual), do: gettext("Accrual")
  defp label(:spend), do: gettext("Spend")
  defp label(nil), do: "—"
  defp label(value), do: to_string(value)

  defp date(%DateTime{} = at, zone),
    do: at |> DateTime.shift_zone!(zone) |> Calendar.strftime("%d.%m.%Y %H:%M")

  defp date(%NaiveDateTime{} = at, zone), do: at |> DateTime.from_naive!("Etc/UTC") |> date(zone)
  defp date(%Date{} = at, _zone), do: Date.to_iso8601(at)
  defp date(_, _), do: "—"

  defp event_time(row, zone),
    do:
      date(Map.get(row, :occurred_at) || Map.get(row, :recorded_at) || Map.get(row, :date), zone)

  defp source_note(%{occurred_at: nil}), do: gettext("Recorded time; event time unavailable")
  defp source_note(_), do: nil
  defp order_number(row), do: "№" <> to_string(row.order_number)
  defp rate(_, 0), do: "—"
  defp rate(value, total), do: "#{Float.round(value * 100 / total, 1)}%"
  defp row_id("money", row), do: "money-#{row.branch_id}-#{row.method}"
  defp row_id(_, row), do: "operation-#{row.id}"

  def staff_page_header(assigns) do
    ~H"""
    <div id="staff-page-header" class="mb-3 flex min-w-0 flex-wrap items-end justify-between gap-3">
      <p class="text-xs text-base-content/60">
        {Date.to_iso8601(elem(@period, 0))} — {Date.to_iso8601(elem(@period, 1))} · {gettext(
          "Time zone"
        )}: {LocalTime.timezone()}
      </p>
      <.form
        for={@period_form}
        id="network-operations-period"
        phx-change="filter"
        class="flex min-w-0 flex-wrap items-center gap-2 [&>fieldset]:mb-0"
      >
        <DelivestWeb.Staff.ReportPeriodFields.preset_period_fields
          id="network-operations-period-select"
          name="period[period]"
          value={@preset}
          options={Enum.map(Analytics.presets(), &{preset_label(&1), &1})}
          from_name="period[from]"
          to_name="period[to]"
          from_value={@period_form[:from].value}
          to_value={@period_form[:to].value}
          calendar_id="network-operations-calendar"
        />
      </.form>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="network-operations" class="space-y-4">
      <div
        :if={@loading}
        id="network-operations-loading"
        role="status"
        aria-label={gettext("Loading report")}
        class="space-y-3"
      >
        <.skeleton class="h-5 w-48" />
        <.skeleton class="h-16 w-full" />
        <.skeleton class="h-16 w-full" />
      </div>
      <p :if={@form_error} id="network-operations-period-error" role="alert" class="text-error">
        {@form_error}
      </p>
      <div
        :if={@error}
        id="network-operations-error"
        role="alert"
        class="rounded-box border border-error p-4"
      >
        <p>{@error}</p>
        <.button id="network-operations-retry" type="button" phx-click="retry" variant="outline">{gettext(
          "Try again"
        )}</.button>
      </div>
      <%= if @report do %>
        <p id="network-operations-coverage" class="text-xs text-base-content/60">
          {gettext(
            "Historical event coverage has not been verified. A missing event is not counted as zero."
          )}
        </p>
        <p
          :if={@report.module_coverage.disabled_branches > 0}
          id="network-operations-module-coverage"
          class="text-sm text-warning"
        >
          {gettext("Module unavailable in %{count} branches",
            count: @report.module_coverage.disabled_branches
          )}
        </p>
        <p
          :if={@report.state == :partial}
          id="network-operations-partial"
          class="rounded-box border border-warning/50 bg-warning/10 p-4 text-sm"
        >
          {gettext("Some source events are missing; these figures are incomplete.")}
        </p>
        <p
          :if={@report.state == :empty}
          id="network-operations-empty"
          class="rounded-box border border-base-300 p-4 text-sm"
        >
          {gettext("No recorded events in this period")}
        </p>
        <section
          :if={@report_kind == "money"}
          id="network-money-summary"
          class="grid gap-3 sm:grid-cols-3"
        >
          <.stat_card label={gettext("Confirmed payments")}>
            {money(@report.summary.paid)}
          </.stat_card>
          <.stat_card label={gettext("Successful refunds")}>
            {money(@report.summary.refunded)}
          </.stat_card>
          <.stat_card label={gettext("Difference")}>
            {money(@report.summary.difference)}
          </.stat_card>
          <p class="sm:col-span-3 text-xs text-base-content/60">
            {gettext(
              "Difference is confirmed payments less successful refunds in this period. It is not profit or a bank balance."
            )}
            {gettext(
              "Payments use the confirmation date. Sales revenue groups completed orders by order creation date."
            )}
          </p>
          <p
            :if={@report.gaps.payments + @report.gaps.refunds > 0}
            class="sm:col-span-3 text-xs text-warning"
          >
            {gettext(
              "Across all recorded history, %{payments} payments and %{refunds} refunds lack a verified event time and cannot be assigned to this period.",
              payments: @report.gaps.payments,
              refunds: @report.gaps.refunds
            )}
          </p>
        </section>
        <section
          :if={@report_kind == "delivery"}
          id="network-delivery-summary"
          class="grid gap-3 sm:grid-cols-4"
        >
          <.stat_card label={gettext("Deliveries")}>{@report.summary.total}</.stat_card>
          <.stat_card label={gettext("Measured")}>{@report.summary.measured}</.stat_card>
          <.stat_card label={gettext("On time")}>
            {rate(
              @report.summary.on_time,
              @report.summary.measured
            )}
          </.stat_card>
          <.stat_card label={gettext("Coverage")}>
            {rate(@report.summary.measured, @report.summary.total)}
          </.stat_card>
          <p class="sm:col-span-4 text-xs text-base-content/60">
            {gettext("Missing source events")}: {@report.summary.missing}
          </p>
        </section>
        <section
          :if={@report_kind == "loyalty"}
          id="network-loyalty-summary"
          class="rounded-box border border-base-300 bg-base-100 p-4"
        >
          <p>{gettext("Internal bonus ledger balance")}: {@report.balance}</p>
          <p :for={{kind, amount} <- @report.by_kind}>{label(kind)}: {amount}</p>
          <p class="mt-2 text-xs text-base-content/60">
            {gettext("External CRM balances are not included.")}
          </p>
          <p
            :if={Map.get(@report, :external_loyalty_branches, 0) > 0}
            class="mt-1 text-xs text-warning"
          >
            {gettext(
              "External CRM loyalty is used in %{count} branches; its transactions and balances are unavailable here.",
              count: @report.external_loyalty_branches
            )}
          </p>
        </section>
        <section
          id="network-operations-table"
          class="overflow-x-auto rounded-box border border-base-300 bg-base-100 p-4"
        >
          <.table
            :if={@report_kind == "money"}
            id="network-operations-rows"
            rows={@report.rows}
            row_id={&row_id("money", &1)}
          >
            <:col :let={row} label={gettext("Branch")}>{branch_name(assigns, row.branch_id)}</:col>
            <:col :let={row} label={gettext("Payment method")}>{label(row.method)}</:col>
            <:col :let={row} label={gettext("Confirmed payments")} numeric={true}>
              {money(row.paid)}
            </:col>
            <:col :let={row} label={gettext("Successful refunds")} numeric={true}>
              {money(row.refunded)}
            </:col>
            <:col :let={row} label={gettext("Difference")} numeric={true}>
              {money(row.difference)}
            </:col>
          </.table>
          <.table
            :if={@report_kind == "payments"}
            id="network-operations-rows"
            rows={@report.rows}
            row_id={&row_id("payments", &1)}
          >
            <:col :let={row} label={gettext("Date")}>
              <span class="inline-flex min-w-0 flex-col">
                <span>{event_time(row, @report.timezone)}</span>
                <small :if={source_note(row)} class="text-warning">{source_note(row)}</small>
              </span>
            </:col>
            <:col :let={row} label={gettext("Branch")}>{branch_name(assigns, row.branch_id)}</:col>
            <:col :let={row} label={gettext("Order")}>{order_number(row)}</:col>
            <:col :let={row} label={gettext("Payment method")}>{label(row.method)}</:col>
            <:col :let={row} label={gettext("Amount")} numeric={true}>{money(row.amount)}</:col>
            <:col :let={row} label={gettext("Status")}>{label(row.status)}</:col>
          </.table>
          <.table
            :if={@report_kind == "refunds"}
            id="network-operations-rows"
            rows={@report.rows}
            row_id={&row_id("refunds", &1)}
          >
            <:col :let={row} label={gettext("Date")}>
              <span class="inline-flex min-w-0 flex-col">
                <span>{event_time(row, @report.timezone)}</span>
                <small :if={source_note(row)} class="text-warning">{source_note(row)}</small>
              </span>
            </:col>
            <:col :let={row} label={gettext("Branch")}>{branch_name(assigns, row.branch_id)}</:col>
            <:col :let={row} label={gettext("Order")}>{order_number(row)}</:col>
            <:col :let={row} label={gettext("Payment")}>{row.payment_id}</:col>
            <:col :let={row} label={gettext("Amount")} numeric={true}>{money(row.amount)}</:col>
            <:col :let={row} label={gettext("Status")}>{label(row.status)}</:col>
            <:col :let={row} label={gettext("Reason")}>{row.reason || "—"}</:col>
          </.table>
          <.table
            :if={@report_kind == "receipts"}
            id="network-operations-rows"
            rows={@report.rows}
            row_id={&row_id("receipts", &1)}
          >
            <:col :let={row} label={gettext("Date")}>{event_time(row, @report.timezone)}</:col>
            <:col :let={row} label={gettext("Branch")}>{branch_name(assigns, row.branch_id)}</:col>
            <:col :let={row} label={gettext("Order")}>{order_number(row)}</:col>
            <:col :let={row} label={gettext("Kind")}>{label(row.kind)}</:col>
            <:col :let={row} label={gettext("Status")}>{label(row.status)}</:col>
            <:col :let={row} label={gettext("Amount")} numeric={true}>{money(row.amount)}</:col>
            <:col :let={row} label={gettext("Provider")}>{row.provider || "—"}</:col>
            <:col :let={row} label={gettext("Error")}>{row.error || "—"}</:col>
          </.table>
          <.table
            :if={@report_kind == "delivery"}
            id="network-operations-rows"
            rows={Map.get(@report, :branch_rows, [])}
            row_id={fn row -> "delivery-branch-#{row.branch_id}" end}
          >
            <:col :let={row} label={gettext("Branch")}>{row.branch_name}</:col>
            <:col :let={row} label={gettext("Deliveries")}>{row.total}</:col>
            <:col :let={row} label={gettext("Measured")}>{row.measured}</:col>
            <:col :let={row} label={gettext("On time")}>{rate(row.on_time, row.measured)}</:col>
            <:col :let={row} label={gettext("Missing source events")}>{row.missing}</:col>
            <:col :let={row} label={gettext("Coverage")}>{rate(row.measured, row.total)}</:col>
          </.table>
          <.table
            :if={@report_kind == "promotions"}
            id="network-operations-rows"
            rows={@report.rows}
            row_id={&row_id("promotions", &1)}
          >
            <:col :let={row} label={gettext("Promotion")}>{row.name}</:col>
            <:col :let={row} label={gettext("ID")}>{row.id}</:col>
            <:col :let={row} label={gettext("Completed order uses")}>{row.uses}</:col>
            <:col :let={row} label={gettext("Discount")} numeric={true}>{money(row.discount)}</:col>
          </.table>
          <p :if={@report_kind == "promotions"} class="mt-2 text-xs text-base-content/60">
            {gettext("Only promotions applied to completed orders are counted.")}
          </p>
          <.table
            :if={@report_kind == "loyalty"}
            id="network-operations-rows"
            rows={@report.rows}
            row_id={&row_id("loyalty", &1)}
          >
            <:col :let={row} label={gettext("Recorded at")}>{event_time(row, @report.timezone)}</:col>
            <:col :let={row} label={gettext("Branch")}>{branch_name(assigns, row.branch_id)}</:col>
            <:col :let={row} label={gettext("Order")}>{row.order_id || "—"}</:col>
            <:col :let={row} label={gettext("Kind")}>{label(row.kind)}</:col>
            <:col :let={row} label={gettext("Amount")} numeric={true}>{row.amount}</:col>
          </.table>
        </section>
        <div :if={Map.has_key?(@report, :pages)} id="network-operations-pagination">
          <.pagination
            meta={
              %Flop.Meta{
                current_page: @report.page,
                page_size: @report.page_size,
                total_pages: @report.pages,
                total_count: @report.total
              }
            }
            id="network-operations-page-size"
            path_fn={
              fn params ->
                report_path(
                  @report_kind,
                  Map.merge(@query, Map.new(params, fn {key, value} -> {key, to_string(value)} end))
                )
              end
            }
          />
        </div>
      <% end %>
    </div>
    """
  end
end
