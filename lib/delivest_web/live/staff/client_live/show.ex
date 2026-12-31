defmodule DelivestWeb.Staff.ClientLive.Show do
  use DelivestWeb, :live_view

  alias Delivest.{Analytics, Identity, Loyalty}
  alias Delivest.Oms.Orders
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  import DelivestWeb.Staff.StatsComponents, only: [stat_card: 1]
  import DelivestWeb.Staff.FoundationComponents, only: [pagination_footer: 1, status_badge: 1]

  on_mount {DelivestWeb.Hooks.Permission, "clients.read"}

  @list_param_keys ~w(search page page_size order_by order_directions filters)
  @return_param_keys ~w(return_row from_segment sort direction mode after)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    staff = socket.assigns.current_staff

    case Identity.get_client(staff, id) do
      {:ok, client} ->
        scope = branch_scope(staff, socket.assigns[:current_branch])
        can_see_orders = scope != []

        can_see_finance =
          branch_permission?(staff, socket.assigns[:current_branch], "finance.read")

        {:ok,
         socket
         |> assign(
           page_title: client.name || client.phone,
           client: client,
           can_see_orders: can_see_orders,
           can_see_finance: can_see_finance,
           list_params: %{},
           back_path: ~p"/staff/clients",
           summary:
             if(can_see_orders,
               do: Analytics.client_summary(client.id, scope, finance?: can_see_finance)
             ),
           order_scope: scope,
           branches: branches(staff),
           active_branch_id: socket.assigns[:active_branch_id],
           expanded: MapSet.new(),
           loyalty_form: to_form(%{"amount" => "", "reason" => ""}),
           loyalty_feedback: nil
         )
         |> assign_loyalty()}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Client not found"))
         |> push_navigate(to: ~p"/staff/clients")}
    end
  end

  @impl true
  def handle_info(event, socket) when event in [:staff_updated, :role_updated] do
    staff = socket.assigns.current_staff
    scope = branch_scope(staff, socket.assigns[:current_branch])
    can_see_orders = scope != []
    can_see_finance = branch_permission?(staff, socket.assigns[:current_branch], "finance.read")

    socket =
      socket
      |> assign(
        can_see_orders: can_see_orders,
        can_see_finance: can_see_finance,
        order_scope: scope,
        branches: branches(staff),
        summary:
          if(can_see_orders,
            do:
              Analytics.client_summary(socket.assigns.client.id, scope, finance?: can_see_finance)
          ),
        expanded: MapSet.new()
      )
      |> assign_order_history(socket.assigns.profile_query)

    {:noreply, socket}
  end

  @impl true
  def handle_params(params, _url, socket) do
    list_params = Map.take(params, @list_param_keys)
    back_path = client_back_path(socket.assigns.client.id, list_params, params)

    {:noreply,
     socket
     |> assign(
       list_params: list_params,
       back_path: back_path,
       profile_query:
         Map.take(
           params,
           @list_param_keys ++ @return_param_keys ++ ~w(orders_page orders_page_size)
         )
     )
     |> assign_order_history(params)}
  end

  defp assign_order_history(%{assigns: %{can_see_orders: true} = assigns} = socket, params) do
    page = positive_int(params["orders_page"], 1)
    page_size = order_page_size(params["orders_page_size"])

    {orders, pagination} =
      Orders.paginate_client_orders(assigns.client.id, assigns.order_scope, page, page_size)

    socket =
      if (is_binary(params["orders_page"]) and
            to_string(pagination.page) != params["orders_page"]) or
           (is_binary(params["orders_page_size"]) and
              to_string(page_size) != params["orders_page_size"]) do
        push_patch(socket,
          to:
            order_history_path(assigns, %{
              "orders_page" => pagination.page,
              "orders_page_size" => page_size
            })
        )
      else
        socket
      end

    visible_ids = MapSet.new(orders, & &1.id)

    assign(socket,
      orders: orders,
      order_pagination: pagination,
      expanded: MapSet.intersection(assigns.expanded, visible_ids)
    )
  end

  defp assign_order_history(socket, _params),
    do: assign(socket, orders: [], order_pagination: nil)

  defp order_page_size(value), do: DelivestWeb.Staff.PaginationPolicy.size(value)

  defp positive_int(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} when integer > 0 -> integer
      _ -> default
    end
  end

  defp positive_int(_value, default), do: default

  defp order_history_path(assigns, overrides) do
    query = Map.merge(assigns.profile_query, overrides)
    ~p"/staff/clients/#{assigns.client.id}?#{query}"
  end

  defp client_back_path(client_id, list_params, params) do
    case Ecto.UUID.cast(params["from_segment"]) do
      {:ok, segment_id} ->
        query =
          params
          |> Map.take(~w(page search sort direction mode after))
          |> Map.put("tab", "clients")

        ~p"/staff/segments/#{segment_id}?#{query}" <> "#client-row-#{client_id}"

      :error ->
        path = ~p"/staff/clients?#{list_params}"
        if params["return_row"] == "true", do: path <> "#clients-#{client_id}", else: path
    end
  end

  @impl true
  def handle_event(
        "adjust_loyalty",
        %{"amount" => amount, "reason" => reason},
        %{assigns: %{loyalty_enabled: true}} = socket
      ) do
    %{current_staff: staff, current_branch: branch, client: client} = socket.assigns
    staff = Identity.fresh_staff(staff)

    result =
      case Integer.parse(String.trim(amount)) do
        {value, ""} when value != 0 -> Loyalty.adjust(staff, branch, client.id, value, reason)
        _invalid -> {:error, :invalid_amount}
      end

    case result do
      {:ok, _entry} ->
        {:noreply,
         socket
         |> assign_loyalty()
         |> assign(
           loyalty_feedback: {:ok, gettext("Balance updated")},
           loyalty_form: to_form(%{"amount" => "", "reason" => ""})
         )
         |> push_event("staff:form-saved", %{})}

      {:error, :reason_required} ->
        {:noreply,
         loyalty_error(socket, amount, reason, gettext("Enter the reason for the correction"))}

      {:error, _reason} ->
        {:noreply, loyalty_error(socket, amount, reason, gettext("Failed to update the balance"))}
    end
  end

  def handle_event("adjust_loyalty", _, socket), do: {:noreply, socket}

  def handle_event("update_page_size", %{"page_size" => size}, socket) do
    path =
      order_history_path(socket.assigns, %{
        "orders_page" => 1,
        "orders_page_size" => order_page_size(size)
      })

    {:noreply, push_patch(socket, to: path)}
  end

  def handle_event("toggle_order", %{"id" => id}, socket) do
    expanded = socket.assigns.expanded

    expanded =
      if MapSet.member?(expanded, id),
        do: MapSet.delete(expanded, id),
        else: MapSet.put(expanded, id)

    {:noreply, assign(socket, expanded: expanded)}
  end

  defp loyalty_error(socket, amount, reason, message) do
    assign(socket,
      loyalty_form: to_form(%{"amount" => amount, "reason" => reason}),
      loyalty_feedback: {:error, message}
    )
  end

  defp assign_loyalty(socket) do
    branch = socket.assigns[:current_branch]
    enabled = branch != nil and Loyalty.enabled?(branch)
    client = socket.assigns.client

    assign(socket,
      loyalty_enabled: enabled,
      loyalty_balance: if(enabled, do: Loyalty.balance(client.id)),
      loyalty_history: if(enabled, do: Loyalty.history(client.id, 10), else: [])
    )
  end

  defp branch_scope(staff, %{id: id}),
    do: if(Identity.authorize(staff, "orders.read", id) == :ok, do: [id], else: [])

  defp branch_scope(_staff, _branch), do: []

  defp branch_permission?(staff, %{id: id}, permission),
    do: Identity.authorize(staff, permission, id) == :ok

  defp branch_permission?(_staff, _branch, _permission), do: false

  defp branches(staff), do: staff |> Identity.list_branch_for_staff() |> Map.new(&{&1.id, &1})

  defp can_edit_order?(assigns, order) do
    Map.has_key?(assigns.branches, order.branch_id) and
      Identity.authorize(assigns.current_staff, "orders.update", order.branch_id) == :ok
  end

  defp items_summary(items) do
    items
    |> Enum.map_join(", ", &"#{&1.title} × #{&1.quantity}")
  end

  defp status_label(:active), do: gettext("Active")
  defp status_label(:blocked), do: gettext("Blocked")
  defp status_label(status), do: to_string(status)

  def staff_back_item(assigns), do: %{path: assigns.back_path, label: gettext("Clients")}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.card class="flex flex-wrap items-center justify-between gap-4 p-4">
        <div class="flex items-center gap-4 min-w-0">
          <div
            aria-hidden="true"
            class="grid size-10 shrink-0 place-items-center rounded-full bg-base-200 font-semibold"
          >
            {(@client.name || @client.phone) |> String.first() |> String.upcase()}
          </div>
          <div class="min-w-0">
            <div class="flex flex-wrap items-center gap-2 mt-1">
              <a
                href={"tel:#{@client.phone}"}
                class="tabular-nums hover:underline"
              >
                {@client.phone}
              </a>
              <.status_badge
                id="client-profile-status"
                label={status_label(@client.status)}
                tone={if(@client.status == :blocked, do: :error, else: :success)}
              />
            </div>
          </div>
        </div>

        <.button
          :if={Identity.can?(@current_staff, "clients.update")}
          variant="outline"
          navigate={~p"/staff/clients/#{@client.id}/edit?#{@list_params}"}
        >
          <.icon name="hero-pencil-square" class="size-4" />
          {gettext("Edit")}
        </.button>
      </.card>

      <div :if={@can_see_orders} id="client-summary" class="grid grid-cols-2 lg:grid-cols-4 gap-3">
        <.stat_card icon="hero-shopping-bag" label={gettext("Orders")}>
          {@summary.orders_count}
        </.stat_card>
        <div :if={@can_see_finance} id="client-finance-stats" class="contents">
          <.stat_card icon="hero-banknotes" label={gettext("Total spent")}>
            {OrderHelpers.money(@summary.spent)}
          </.stat_card>
          <.stat_card icon="hero-receipt-percent" label={gettext("Average check")}>
            {OrderHelpers.money(@summary.avg_check)}
          </.stat_card>
        </div>
        <.stat_card icon="hero-clock" label={gettext("Last order")}>
          {OrderHelpers.local_datetime(@summary.last_order_at)}
        </.stat_card>
      </div>

      <.card :if={@client.operator_note not in [nil, ""]} class="p-4">
        <h2 class="font-bold">{gettext("Operator note")}</h2>
        <p class="whitespace-pre-wrap">{@client.operator_note}</p>
      </.card>
      <div class="grid grid-cols-1 gap-6 items-start xl:grid-cols-[minmax(18rem,1fr)_minmax(0,2fr)]">
        <div class="min-w-0 space-y-6">
          <.live_component
            :if={@active_branch_id && Identity.can?(@current_staff, "promotions.update")}
            module={DelivestWeb.Staff.ClientLive.ClientCodesComponent}
            id="client-codes"
            client={@client}
            branch_id={@active_branch_id}
            current_staff={@current_staff}
          />
          <.card :if={@loyalty_enabled} id="client-loyalty" class="p-4 space-y-3">
            <h2 class="font-bold">{gettext("Loyalty")}</h2>
            <div
              id="client-loyalty-balance"
              class="flex items-center gap-1 text-2xl font-bold text-amber-500"
            >
              <.icon name="hero-star-solid" class="size-5" />
              {@loyalty_balance}
            </div>
            <ul :if={@loyalty_history != []} class="space-y-1 text-sm">
              <li
                :for={entry <- @loyalty_history}
                id={"loyalty-entry-#{entry.id}"}
                class="flex items-center justify-between gap-3"
              >
                <span class="text-base-content/60">
                  {OrderHelpers.local_datetime(entry.inserted_at)} · {entry.reason || entry.kind}
                </span>
                <span class={[entry.amount < 0 && "text-error", entry.amount >= 0 && "text-success"]}>
                  {if entry.amount > 0, do: "+"}{entry.amount}
                </span>
              </li>
            </ul>
            <.form
              :if={
                @current_branch &&
                  Identity.authorize(@current_staff, "clients.update", @current_branch.id) == :ok
              }
              for={@loyalty_form}
              id="loyalty-adjust-form"
              data-staff-dirty
              phx-submit="adjust_loyalty"
              class="space-y-2 border-t border-base-300 pt-3"
            >
              <.input
                field={@loyalty_form[:amount]}
                type="number"
                label={gettext("Amount")}
                placeholder="+50 / -20"
                required
              />
              <.input
                field={@loyalty_form[:reason]}
                type="text"
                label={gettext("Reason")}
                required
              />
              <.button variant="outline" type="submit" phx-disable-with={gettext("Saving...")}>{gettext(
                "Apply"
              )}</.button>
            </.form>
            <p
              :if={@loyalty_feedback}
              id="client-loyalty-result"
              role={if(elem(@loyalty_feedback, 0) == :error, do: "alert", else: "status")}
              class={["staff-alert", elem(@loyalty_feedback, 0) == :ok && "staff-alert-neutral"]}
            >
              {elem(@loyalty_feedback, 1)}
            </p>
          </.card>
          <.card :if={@can_see_orders} id="client-favourites" class="p-4 space-y-3">
            <h2 class="font-bold">{gettext("Favourite products")}</h2>
            <.table
              id="client-favourite-products"
              rows={@summary.favourites}
              empty_title={gettext("No orders yet")}
            >
              <:col :let={item} label={gettext("Product")}>{item.title}</:col>
              <:col :let={item} label={gettext("Quantity")} numeric>{item.quantity}</:col>
            </.table>
            <dl class="text-sm space-y-1.5">
              <div class="flex justify-between gap-3">
                <dt class="text-base-content/60">{gettext("Client since")}</dt>
                <dd>{OrderHelpers.local_datetime(@client.inserted_at)}</dd>
              </div>
              <div class="flex justify-between gap-3">
                <dt class="text-base-content/60">{gettext("First order")}</dt>
                <dd>{OrderHelpers.local_datetime(@summary.first_order_at)}</dd>
              </div>
            </dl>
          </.card>
        </div>

        <.card class="min-w-0">
          <div class="p-4 border-b border-base-200 flex items-center justify-between">
            <h2 class="font-bold">{gettext("Order history")}</h2>
          </div>

          <p :if={!@can_see_orders} class="p-6 text-sm text-base-content/60">
            {gettext("You don't have permission to view orders.")}
          </p>

          <.empty_state
            :if={@can_see_orders and @orders == []}
            title={gettext("The client has no orders yet.")}
          />

          <div :if={@orders != []} class="staff-table-scroll">
            <table id="client-order-history" class="staff-table" aria-label={gettext("Order history")}>
              <thead>
                <tr>
                  <th scope="col">{gettext("Order")}</th>
                  <th scope="col">{gettext("Created At")}</th>
                  <th scope="col">{gettext("Status")}</th>
                  <th scope="col">{gettext("Branch")}</th>
                  <th :if={@can_see_finance} scope="col" class="text-right">{gettext("Total")}</th>
                </tr>
              </thead>
              <tbody>
                <%= for order <- @orders do %>
                  <% expanded? = MapSet.member?(@expanded, order.id) %>
                  <tr id={"client-order-#{order.id}"}>
                    <th scope="row" class="max-w-44">
                      <button
                        type="button"
                        phx-click="toggle_order"
                        phx-value-id={order.id}
                        aria-expanded={expanded?}
                        aria-controls={"client-order-detail-#{order.id}"}
                        class="staff-button staff-button-ghost whitespace-nowrap"
                      >
                        <span class="tabular-nums">#{order.number}</span>
                        <.icon
                          name={if(expanded?, do: "hero-chevron-up", else: "hero-chevron-down")}
                          class="size-4"
                        />
                      </button>
                      <p class="truncate text-xs font-normal staff-muted">
                        {items_summary(order.items)}
                      </p>
                    </th>
                    <td class="whitespace-nowrap tabular-nums">
                      {OrderHelpers.local_datetime(order.inserted_at)}
                    </td>
                    <td>
                      <.status_badge
                        id={"client-order-status-#{order.id}"}
                        label={OrderHelpers.status_label(order.status)}
                        tone={
                          case order.status do
                            :completed -> :success
                            :cancelled -> :error
                            :preparing -> :warning
                            _ -> :info
                          end
                        }
                      />
                    </td>
                    <td>
                      {(@branches[order.branch_id] && @branches[order.branch_id].name) || "—"}
                      <p class="text-xs staff-muted">
                        {OrderHelpers.fulfillment_label(order.fulfillment_type)}
                      </p>
                    </td>
                    <td :if={@can_see_finance} class="whitespace-nowrap text-right tabular-nums">
                      {OrderHelpers.money(order.total_amount)}
                    </td>
                  </tr>
                  <tr id={"client-order-detail-#{order.id}"} hidden={!expanded?}>
                    <td colspan={if(@can_see_finance, do: 5, else: 4)}>
                      <div :if={expanded?} class="space-y-3">
                        <ul class="rounded-box bg-base-200/50 p-3 space-y-1.5 text-sm">
                          <li :for={item <- order.items} class="flex justify-between gap-3">
                            <span class="truncate">{item.title} × {item.quantity}</span>
                            <span :if={@can_see_finance} class="font-mono shrink-0">
                              {OrderHelpers.money(item.price * item.quantity)}
                            </span>
                          </li>
                        </ul>
                        <p
                          :if={@can_see_finance and order.promotions != []}
                          class="text-sm text-success"
                        >
                          <.icon name="hero-receipt-percent" class="size-4" />
                          {Enum.map_join(order.promotions, ", ", &(&1.code || &1.name))} · −{OrderHelpers.money(
                            order.discount_amount
                          )}
                        </p>
                        <div class="flex flex-wrap items-center justify-between gap-2 text-sm">
                          <span class="text-base-content/60">
                            {gettext("Payment")}: {OrderHelpers.payment_label(order.payment_method)}
                            <span :if={order.comment}> · {order.comment}</span>
                          </span>
                          <.button
                            :if={Map.has_key?(@branches, order.branch_id)}
                            variant="outline"
                            id={"client-order-open-#{order.id}"}
                            navigate={~p"/staff/b/#{@branches[order.branch_id]}/orders/#{order.id}"}
                            class="ml-auto"
                          >
                            <.icon name="hero-arrow-top-right-on-square" class="size-4" />
                            {gettext("Open order")}
                          </.button>
                          <.button
                            :if={can_edit_order?(assigns, order)}
                            variant="outline"
                            navigate={
                              ~p"/staff/b/#{@branches[order.branch_id]}/orders/#{order.id}/edit"
                            }
                          >
                            <.icon name="hero-pencil-square" class="size-4" />
                            {gettext("Edit Order")}
                          </.button>
                        </div>
                      </div>
                    </td>
                  </tr>
                <% end %>
              </tbody>
            </table>
          </div>
          <div
            :if={@order_pagination && @order_pagination.total > 20}
            class="border-t border-base-200 p-4"
          >
            <.pagination_footer
              id="client-order-history-pagination"
              count_label={ngettext("%{count} order", "%{count} orders", @order_pagination.total)}
              page={@order_pagination}
              path_fn={
                fn %{"page" => page} ->
                  order_history_path(assigns, %{"orders_page" => page})
                end
              }
            />
          </div>
        </.card>
      </div>
    </div>
    """
  end
end
