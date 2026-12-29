defmodule DelivestWeb.Staff.DashboardLive.Widgets do
  use DelivestWeb, :html

  alias Delivest.Oms.Order
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  import DelivestWeb.Staff.StatsComponents

  attr :id, :string, required: true
  attr :data, :map, required: true

  def widget(assigns) do
    ~H"""
    <%= case @id do %>
      <% "attention" -> %>
        <section
          id="dashboard-problem-orders"
          data-slot="card"
          class="dashboard-widget-card dashboard-attention-card"
        >
          <h2
            :if={@data.problem_count == 0 and @data.created_count == 0 and @data.ready_count == 0}
            id="dashboard-attention-empty"
            class="dashboard-kpi-heading"
          >
            <span>{gettext("No orders need attention")}</span>
            <.icon name="hero-check-circle" class="dashboard-kpi-icon size-4 text-success" />
          </h2>
          <h2
            :if={@data.problem_count + @data.created_count + @data.ready_count > 0}
            class="dashboard-kpi-heading"
          >
            <span>{gettext("Needs attention")}</span>
            <.icon name="hero-bell-alert" class="dashboard-kpi-icon size-4" />
          </h2>
          <div
            :if={@data.problem_count + @data.created_count + @data.ready_count > 0}
            class="dashboard-attention-grid"
          >
            <.attention_count
              id="dashboard-alert-problem"
              label={gettext("Problem orders")}
              count={@data.problem_count}
              href={@data.problem_href}
            />
            <.attention_count
              id="dashboard-alert-waiting"
              label={gettext("Awaiting confirmation")}
              count={@data.created_count}
              href={@data.created_href}
            />
            <.attention_count
              id="dashboard-alert-ready"
              label={gettext("Ready for handoff")}
              count={@data.ready_count}
              href={@data.ready_href}
            />
          </div>
        </section>
      <% "quick_actions" -> %>
        <section data-slot="card" class="dashboard-widget-card">
          <h2 class="dashboard-widget-title">
            <.icon name="hero-bolt" class="size-5 text-primary" />{gettext("Quick actions")}
          </h2>
          <div class="dashboard-actions-grid">
            <.link :for={action <- @data.actions} navigate={action.href} class="dashboard-action-link">
              <.icon name={action.icon} class="size-5" /><span>{action.label}</span>
            </.link>
          </div>
          <p :if={@data.actions == []} class="text-sm staff-muted mt-3">
            {gettext("Choose actions in the catalog")}
          </p>
        </section>
      <% "revenue" -> %>
        <.dashboard_kpi
          icon="hero-banknotes"
          label={gettext("Revenue today")}
          change={@data.revenue_change}
          delta={@data.revenue_delta}
          hint={@data.revenue_hint}
          money
        >
          {OrderHelpers.money(@data.summary.revenue)}
        </.dashboard_kpi>
      <% "orders" -> %>
        <.dashboard_kpi
          icon="hero-shopping-bag"
          label={gettext("Orders today")}
          change={@data.orders_change}
          delta={@data.orders_delta}
          hint={@data.orders_hint}
        >
          {@data.summary.orders_count}
        </.dashboard_kpi>
      <% "avg_check" -> %>
        <.dashboard_kpi
          icon="hero-receipt-percent"
          label={gettext("Average check")}
          change={@data.avg_change}
          delta={@data.avg_delta}
          money
        >
          {OrderHelpers.money(@data.summary.avg_check)}
        </.dashboard_kpi>
      <% "in_work" -> %>
        <.dashboard_kpi
          icon="hero-fire"
          label={gettext("In work now")}
          change={nil}
          hint={@data.cancelled_hint}
        >
          {@data.in_work}
        </.dashboard_kpi>
      <% "hourly" -> %>
        <section data-slot="card" class="dashboard-widget-card dashboard-hourly-card">
          <div class="flex items-center justify-between gap-3">
            <h2 class="dashboard-widget-title">{gettext("Orders by hour")}</h2>
            <.link
              :if={@data.statistics_action}
              id="dashboard-hourly-statistics"
              navigate={@data.statistics_action && @data.statistics_action.href}
              class="text-xs text-primary hover:underline"
            >{gettext("Statistics")}</.link>
          </div>
          <p
            :if={@data.summary.orders_count == 0}
            id="dashboard-hourly-empty"
            class="mt-3 text-sm staff-muted"
          >
            {gettext("No orders yet today")}
          </p>
          <.analytics_chart
            :if={!@data.no_hourly_sales}
            id="dashboard-orders-by-hour-plot"
            label={gettext("Orders by hour")}
            height="h-52"
            data={@data.hourly_chart}
          >
            <details class="text-xs">
              <summary class="cursor-pointer">{gettext("Chart data")}</summary>
              <div class="dashboard-chart-table">
                <table class="staff-table">
                  <thead>
                    <tr>
                      <th>{gettext("Time")}</th><th>{gettext("Today")}</th><th>
                        {gettext("Yesterday")}
                      </th><th>
                        {gettext("Revenue")} ({gettext("Before refunds")})
                      </th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr :for={row <- @data.hourly_rows}>
                      <td>{String.pad_leading(to_string(row.hour), 2, "0")}:00</td><td>
                        {if is_nil(row.orders), do: "—", else: row.orders}
                      </td><td>
                        {row.yesterday_orders}
                      </td><td>
                        {if is_nil(row.revenue), do: "—", else: OrderHelpers.money(row.revenue)}
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </details>
          </.analytics_chart>
        </section>
      <% "cumulative_revenue" -> %>
        <section data-slot="card" class="dashboard-widget-card">
          <h2 class="dashboard-widget-title">{gettext("Revenue through the day")}</h2>
          <.analytics_chart
            id="dashboard-cumulative-revenue-plot"
            label={gettext("Revenue through the day")}
            height="h-52"
            data={@data.cumulative_chart}
          >
            <details class="text-xs">
              <summary class="cursor-pointer">{gettext("Chart data")}</summary>
              <div class="dashboard-chart-table">
                <table class="staff-table">
                  <thead>
                    <tr>
                      <th>{gettext("Time")}</th><th>
                        {gettext("Revenue")} ({gettext("Before refunds")})
                      </th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr :for={row <- @data.cumulative}>
                      <td>{row.hour}:00</td><td>{OrderHelpers.money(row.revenue)}</td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </details>
          </.analytics_chart>
        </section>
      <% "top_products" -> %>
        <section data-slot="card" class="dashboard-widget-card">
          <h2 class="dashboard-widget-title">{gettext("Best sellers today")}</h2>
          <p
            :if={@data.top_products == []}
            id="dashboard-top-products-empty"
            class="mt-3 text-sm staff-muted"
          >
            {gettext("No sales yet today")}
          </p>
          <ol
            :if={@data.top_products != []}
            id="dashboard-top-products-plot"
            class="dashboard-product-list"
          >
            <li
              :for={{row, rank} <- Enum.with_index(@data.top_products, 1)}
              id={"dashboard-product-#{row.product_id}"}
              class="dashboard-product-row"
            >
              <span class="dashboard-product-rank">{rank}</span>
              <span class="dashboard-product-name">{row.title}</span>
              <span class="dashboard-product-quantity">{row.quantity} ×</span>
              <span class="dashboard-product-revenue">{OrderHelpers.money(row.revenue)}</span>
            </li>
          </ol>
        </section>
      <% "latest_orders" -> %>
        <section data-slot="card" class="dashboard-widget-card dashboard-latest-card">
          <div class="dashboard-latest-header">
            <h2 class="dashboard-widget-title">{gettext("Latest orders")}</h2>
            <div class="dashboard-status-chips">
              <span
                :for={status <- [:created, :accepted, :preparing, :ready, :delivering, :completed]}
                :if={Map.get(@data.status_counts, status, 0) > 0}
                class={["staff-badge", OrderHelpers.status_color(status)]}
              >{OrderHelpers.status_label(status)}: {Map.get(@data.status_counts, status)}</span>
            </div>
          </div>
          <p
            :if={@data.latest_orders == []}
            id="dashboard-latest-empty"
            class="p-4 text-sm staff-muted"
          >
            {gettext("No orders yet today")}
          </p>
          <div :if={@data.latest_orders != []} class="dashboard-latest-list staff-table-scroll">
            <table
              id="dashboard-latest-table"
              class="staff-table"
              aria-label={gettext("Latest orders")}
            >
              <thead>
                <tr>
                  <th scope="col">{gettext("Order")}</th>
                  <th scope="col">{gettext("Status")}</th>
                  <th scope="col" class="text-right">{gettext("Total")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={order <- @data.latest_orders} id={"dashboard-order-#{order.id}"}>
                  <th scope="row">
                    <% order_branch = Map.get(@data.order_branch_by_id, order.branch_id) %>
                    <.link
                      :if={order_branch}
                      navigate={~p"/staff/b/#{order_branch}/orders/#{order.id}"}
                      class="font-semibold tabular-nums hover:underline"
                    >#{Order.short_number(order)}</.link>
                    <span :if={!order_branch} class="font-semibold tabular-nums">
                      #{Order.short_number(order)}
                    </span>
                    <div class="staff-muted mt-1 text-xs">
                      {OrderHelpers.order_time(order.inserted_at, order.branch_id)} · {OrderHelpers.fulfillment_label(
                        order.fulfillment_type
                      )}
                      <span :if={@data.branch_names[order.branch_id]}>· {@data.branch_names[
                        order.branch_id
                      ]}</span>
                    </div>
                    <%= if order.client_id do %>
                      <.link
                        :if={@data.can_clients}
                        navigate={~p"/staff/clients/#{order.client_id}"}
                        class="staff-muted mt-1 block text-xs hover:underline"
                      >
                        {order.customer_name || order.customer_phone}
                      </.link>
                      <span :if={!@data.can_clients} class="staff-muted mt-1 block text-xs">
                        {order.customer_name || order.customer_phone}
                      </span>
                    <% end %>
                  </th>
                  <td>
                    <span class={["staff-badge", OrderHelpers.status_color(order.status)]}>{OrderHelpers.status_label(
                      order.status
                    )}</span>
                  </td>
                  <td class="text-right font-semibold tabular-nums whitespace-nowrap">
                    {OrderHelpers.money(order.total_amount)}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>
      <% "branch_summary" -> %>
        <section id="dashboard-branch-summary" data-slot="card" class="dashboard-widget-card">
          <h2 class="dashboard-widget-title">{gettext("Branches today")}</h2>
          <div class="staff-table-scroll mt-3">
            <table
              id="dashboard-branches-table"
              class="staff-table"
              aria-label={gettext("Branches today")}
            >
              <thead>
                <tr>
                  <th scope="col">{gettext("Branch")}</th>
                  <th :if={@data.can_stats} scope="col">{gettext("Revenue")}</th>
                  <th :if={@data.can_stats} scope="col">{gettext("Orders")}</th>
                  <th :if={@data.can_orders} scope="col">{gettext("Problem orders")}</th>
                  <th :if={@data.can_orders} scope="col">{gettext("Awaiting confirmation")}</th>
                  <th :if={@data.can_orders} scope="col">{gettext("Ready for handoff")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={branch <- @data.branch_summary} id={"dashboard-branch-#{branch.id}"}>
                  <th scope="row">
                    <.link
                      :if={branch.dashboard_href}
                      navigate={branch.dashboard_href}
                      class="font-semibold hover:underline"
                    >{branch.name}</.link>
                    <span :if={!branch.dashboard_href} class="font-semibold">{branch.name}</span>
                  </th>
                  <td :if={@data.can_stats} class="whitespace-nowrap tabular-nums">
                    {OrderHelpers.money(branch.revenue)}
                  </td>
                  <td :if={@data.can_stats}>{branch.orders}</td>
                  <td :if={@data.can_orders}>
                    <.link
                      :if={branch.problem_href}
                      navigate={branch.problem_href}
                      class="underline underline-offset-4"
                    >{branch.problems}</.link>
                    <span :if={!branch.problem_href}>{branch.problems}</span>
                  </td>
                  <td :if={@data.can_orders}>
                    <.link
                      :if={branch.created_href}
                      navigate={branch.created_href}
                      class="underline underline-offset-4"
                    >{branch.created}</.link>
                    <span :if={!branch.created_href}>{branch.created}</span>
                  </td>
                  <td :if={@data.can_orders}>
                    <.link
                      :if={branch.ready_href}
                      navigate={branch.ready_href}
                      class="underline underline-offset-4"
                    >{branch.ready}</.link>
                    <span :if={!branch.ready_href}>{branch.ready}</span>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>
    <% end %>
    """
  end

  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :change, :any, required: true
  attr :delta, :any, default: nil
  attr :hint, :string, default: nil
  attr :money, :boolean, default: false
  slot :inner_block, required: true

  defp dashboard_kpi(assigns) do
    ~H"""
    <section data-slot="card" class="dashboard-widget-card dashboard-kpi-card">
      <div class="dashboard-kpi-heading">
        <span>{@label}</span>
        <.icon name={@icon} class="dashboard-kpi-icon size-4" />
      </div>
      <p class="dashboard-kpi-value">
        {render_slot(@inner_block)}
      </p>
      <p class="dashboard-kpi-context">
        <span
          :if={is_number(@delta)}
          class={[
            @delta > 0 && "text-success",
            @delta < 0 && "text-error",
            "font-medium tabular-nums"
          ]}
        >{if @delta > 0, do: "+"}{@delta}%</span>
        <span
          :if={is_nil(@delta) and is_number(@change) and @change != 0}
          class={[
            @change > 0 && "text-success",
            @change < 0 && "text-error",
            "font-medium tabular-nums"
          ]}
        >{if @change > 0, do: "+"}{if @money, do: OrderHelpers.money(@change), else: @change}</span>
        <span :if={@hint} class="dashboard-kpi-hint">{@hint}</span>
      </p>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :id, :string, required: true
  attr :count, :integer, required: true
  attr :href, :string, default: nil

  defp attention_count(assigns) do
    ~H"""
    <div id={@id} class="dashboard-attention-item">
      <p class="dashboard-attention-value">{@count}</p>
      <.link :if={@href} navigate={@href} class="dashboard-attention-label">{@label}</.link>
      <p :if={!@href} class="dashboard-attention-label">{@label}</p>
    </div>
    """
  end
end
