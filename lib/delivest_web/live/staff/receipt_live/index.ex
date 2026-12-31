defmodule DelivestWeb.Staff.ReceiptLive.Index do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents,
    only: [filter_bar: 1, pagination_footer: 1, status_badge: 1]

  alias Delivest.{Fiscal, Identity}
  alias Delivest.Integrations.StaffAccess
  alias Delivest.Fiscal.Receipt
  alias DelivestWeb.Staff.PaginationPolicy

  on_mount {DelivestWeb.Hooks.Permission, "orders.read"}

  @filters ~w(problem pending wait done fail)

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: gettext("Receipts"))}

  @impl true
  def handle_params(params, url, socket) do
    status = if params["status"] in @filters, do: String.to_existing_atom(params["status"])

    query =
      params
      |> Map.take(~w(status search from to page page_size))
      |> Map.filter(fn {_key, value} -> is_binary(value) end)

    {receipts, pagination} = Fiscal.list_branch_page(socket.assigns.current_branch.id, query)

    if (is_binary(params["page"]) and to_string(pagination.page) != params["page"]) or
         (is_binary(params["page_size"]) and
            to_string(pagination.page_size) != params["page_size"]) do
      {:noreply,
       push_patch(socket,
         to: PaginationPolicy.canonical_url(url, pagination.page, pagination.page_size)
       )}
    else
      {:noreply,
       assign(socket,
         status: status,
         query: query,
         pagination: pagination,
         receipts: receipts
       )}
    end
  end

  @impl true
  def handle_event("filter", params, socket) do
    query =
      socket.assigns.query
      |> Map.merge(Map.take(params, ~w(search from to)))
      |> Map.put("page", 1)

    {:noreply, push_patch(socket, to: receipt_path(socket.assigns, query))}
  end

  def handle_event("update_page_size", %{"page_size" => size}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         receipt_path(
           socket.assigns,
           Map.merge(socket.assigns.query, %{"page_size" => size, "page" => 1})
         )
     )}
  end

  def staff_page_header(assigns) do
    assigns =
      assign(assigns,
        filters: filters(),
        show_fiscal:
          Identity.can?(assigns.current_staff, "integrations.read") and
            StaffAccess.allowed?(:atol),
        show_printing: Identity.can?(assigns.current_staff, "franchise.update")
      )

    ~H"""
    <.page_toolbar id="receipts-toolbar" more_icon_only={not (@show_fiscal or @show_printing)}>
      <:filters>
        <div class="flex min-w-0 flex-wrap items-center gap-2 min-[800px]:flex-nowrap">
          <div class="staff-tabs staff-tabs-box max-w-64 shrink-0 flex-nowrap overflow-x-auto">
            <.link
              :for={{value, label} <- @filters}
              id={"receipts-filter-#{value || "all"}"}
              patch={
                receipt_path(
                  assigns,
                  Map.merge(@query, %{"status" => value && to_string(value), "page" => 1})
                )
              }
              class={["staff-tab staff-tab-sm", @status == value && "staff-tab-active"]}
            >{label}</.link>
          </div>
          <.filter_bar
            id="receipts-filter"
            query={@query["search"] || ""}
            query_name="search"
            query_placeholder={gettext("Search")}
            reset_path={receipt_path(assigns, %{})}
            event="filter"
            active={
              @status != nil or @query["from"] not in [nil, ""] or @query["to"] not in [nil, ""]
            }
            history_filters={%{"from" => @query["from"], "to" => @query["to"]}}
            compact
          >
            <:filter>
              <div>
                <label for="receipts-from" class="sr-only">{gettext("From")}</label>
                <input
                  id="receipts-from"
                  name="from"
                  type="date"
                  data-range-date
                  value={@query["from"]}
                  class="staff-input staff-input-sm w-32"
                />
              </div>
              <div>
                <label for="receipts-to" class="sr-only">{gettext("To")}</label>
                <input
                  id="receipts-to"
                  name="to"
                  type="date"
                  data-range-date
                  value={@query["to"]}
                  class="staff-input staff-input-sm w-32"
                />
              </div>
              <.calendar_control id="receipts-calendar" fields={["from", "to"]} />
            </:filter>
          </.filter_bar>
        </div>
      </:filters>
      <:more_actions>
        <.button
          :if={@show_fiscal}
          variant="outline"
          id="receipts-fiscal-setup"
          navigate={~p"/staff/b/#{@current_branch}/integrations/fiscal"}
          class="staff-button-sm justify-start"
        >{gettext("Branch fiscal settings")}</.button>
        <.button
          :if={@show_printing}
          variant="outline"
          id="receipts-network-templates"
          navigate={~p"/staff/franchise/printing"}
          class="staff-button-sm justify-start"
        >{gettext("Network print templates")}</.button>
        <.table_columns_menu
          id="receipts"
          staff_id={to_string(@current_staff.id)}
          separator={@show_fiscal or @show_printing}
          columns={[
            %{key: "column-0", label: gettext("Order")},
            %{key: "column-1", label: gettext("Receipt"), secondary: true},
            %{key: "column-2", label: gettext("Amount")},
            %{key: "column-3", label: gettext("Status")},
            %{key: "column-4", label: gettext("Created at")}
          ]}
        />
      </:more_actions>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, filters: filters())

    ~H"""
    <div id="receipts-page" class="space-y-6">
      <p
        :if={Delivest.Gateway.crm?(@current_branch, :receipts)}
        id="receipts-external-owner"
        role="status"
        class="staff-alert staff-alert-info"
      >
        {gettext(
          "New receipts are managed by the connected system. Existing fiscal obligations remain visible here."
        )}
      </p>

      <.card>
        <.table
          id="receipts"
          show_column_chooser={false}
          rows={@receipts}
          row_id={fn {receipt, _number} -> "receipt-row-#{receipt.id}" end}
          empty_title={if @query == %{}, do: gettext("No receipts"), else: gettext("Nothing found")}
        >
          <:col :let={{receipt, number}} label={gettext("Order")}>
            <.link
              navigate={~p"/staff/b/#{@current_branch}/orders/#{receipt.order_id}"}
              class="staff-link staff-link-primary"
            >
              {number}
            </.link>
          </:col>
          <:col :let={{receipt, _number}} label={gettext("Receipt")} secondary>
            {kind(receipt.kind)}
          </:col>
          <:col :let={{receipt, _number}} label={gettext("Amount")} numeric>
            <span class="tabular-nums">{Delivest.Money.format(receipt.amount)}</span>
          </:col>
          <:col :let={{receipt, _number}} label={gettext("Status")}>
            <div class="min-w-0 space-y-1">
              <.status_badge
                id={"receipt-status-#{receipt.id}"}
                label={status(receipt.status)}
                tone={status_tone(receipt.status)}
                class="staff-badge-sm whitespace-nowrap"
              />
              <a
                :if={url = Receipt.ofd_url(receipt)}
                href={url}
                target="_blank"
                class="staff-link text-xs ml-2"
              >
                {gettext("OFD")}
              </a>
              <div :if={receipt.status == :fail} class="text-xs text-error">{receipt.error}</div>
            </div>
          </:col>
          <:col :let={{receipt, _number}} label={gettext("Created at")}>
            <span class="text-sm text-base-content/70">
              {receipt.inserted_at
              |> Delivest.LocalTime.local(@current_branch)
              |> Calendar.strftime("%d.%m %H:%M")}
            </span>
          </:col>
        </.table>
        <.pagination_footer
          id="receipts-footer"
          page_size_id="receipts-page-size"
          count_label={gettext("%{count} receipts", count: @pagination.total)}
          page={@pagination}
          path_fn={fn overrides -> receipt_path(assigns, Map.merge(@query, overrides)) end}
        />
      </.card>
    </div>
    """
  end

  defp receipt_path(assigns, params) do
    params = Map.reject(params, fn {_key, value} -> value in [nil, "", []] end)
    ~p"/staff/b/#{assigns.current_branch}/finance/receipts?#{params}"
  end

  defp filters,
    do: [
      {nil, gettext("All")},
      {:problem, gettext("Need attention")},
      {:pending, gettext("Sending")},
      {:wait, gettext("Processing")},
      {:done, gettext("Issued")},
      {:fail, gettext("Failed")}
    ]

  defp kind(:sell), do: gettext("Sale receipt")
  defp kind(:sell_refund), do: gettext("Refund receipt")
  defp kind(_kind), do: gettext("Correction receipt")

  defp status(:pending), do: gettext("Sending")
  defp status(:wait), do: gettext("Processing")
  defp status(:done), do: gettext("Issued")
  defp status(:fail), do: gettext("Failed")

  defp status_tone(:done), do: :success
  defp status_tone(:fail), do: :error
  defp status_tone(_status), do: :warning
end
