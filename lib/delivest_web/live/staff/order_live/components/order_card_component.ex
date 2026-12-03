defmodule DelivestWeb.Staff.OrderLive.Components.OrderCardComponent do
  use DelivestWeb, :html

  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.{Couriers, Identity, LocalTime, Payments}
  alias Delivest.Integrations.YandexDelivery
  alias Delivest.Integrations.{Channels, Crm}
  alias Delivest.Integrations.Crm.SyncState
  alias Delivest.Integrations.YandexEda.OrderConfirmation
  alias Delivest.Fiscal.Receipt
  alias Delivest.Oms.{OrderFlow, OrderLock}
  alias Delivest.Oms.Workers.StaleOrderWorker
  alias DelivestWeb.Staff.OrderLive.{CancelReasons, NextStep, OrderHelpers}
  alias DelivestWeb.Staff.CourierLive.LocationComponents
  alias DelivestWeb.Staff.OrderLive.Components.OrderClock

  attr :id, :string, required: true
  attr :order, :map, required: true
  attr :current_staff, :map, required: true
  attr :current_branch, :map, required: true
  attr :printing, :map, default: nil
  attr :return_query, :map, default: %{}
  attr :delivery_minutes, :integer, required: true
  attr :couriers, :list, default: []
  attr :estimable, :boolean, default: false
  attr :own_couriers_enabled, :boolean, default: false
  attr :positions, :list, default: nil
  attr :pickup, :map, default: nil
  attr :crm_retry_at, :any, default: :lookup
  attr :expanded, :boolean, default: false
  attr :capability_revision, :integer, default: 0

  def render_card(assigns) do
    assigns = prepare(assigns)
    order = assigns.order

    editable_payment? =
      not assigns.crm_managed and Identity.can?(assigns.current_staff, "orders.update") and
        OrderLock.payment_method_switchable?(order)

    assigns = assign(assigns, :editable_payment, editable_payment?)

    ~H"""
    <.card_body {assigns} />
    """
  end

  attr :id, :string, required: true
  attr :order, :map, required: true
  attr :current_staff, :map, required: true
  attr :current_branch, :map, required: true
  attr :printing, :map, required: true
  attr :return_query, :map, required: true
  attr :delivery_minutes, :integer, required: true
  attr :couriers, :list, required: true
  attr :estimable, :boolean, required: true
  attr :own_couriers_enabled, :boolean, required: true
  attr :capability_revision, :integer, required: true

  def render_queue_card(assigns) do
    assigns =
      assigns
      |> assign(positions: nil, pickup: nil, crm_retry_at: nil, expanded: false)
      |> prepare()
      |> assign(:deadline, OrderClock.display_deadline(assigns.order, assigns.delivery_minutes))

    ~H"""
    <article
      id={@id}
      data-status={@status}
      data-capability-revision={@capability_revision}
      class="orders-queue-card"
      aria-label={gettext("Order #%{number}", number: Delivest.Oms.Order.short_number(@order))}
    >
      <header class="orders-card-heading">
        <div class="orders-card-price">
          <strong>{OrderHelpers.money(@order.total_amount)}</strong>
          <.payment_badge order={@order} />
          <span>{queue_payment_method(@order.payment_method)}</span>
        </div>
        <.link
          id={"order-view-#{@order.id}"}
          patch={~p"/staff/b/#{@current_branch}/orders/#{@order.id}?#{@return_query}"}
          title={@order.number}
          data-order-open
          aria-label={gettext("Order #%{number}", number: Delivest.Oms.Order.short_number(@order))}
          class="orders-card-number order-card-number"
        >
          #{Delivest.Oms.Order.short_number(@order)}
        </.link>
        <div class="orders-card-meta">
          <time datetime={DateTime.to_iso8601(@order.inserted_at)}>
            <span class="orders-card-created-label">Создан</span> {OrderHelpers.order_time_in_zone(
              @order.inserted_at,
              @timezone
            )}
          </time>
          <span
            :if={source_label(@order)}
            id={"order-source-#{@order.id}"}
          >
            {source_label(@order)}
          </span>
        </div>
        <div class="orders-card-fulfillment">
          <.icon name={fulfillment_icon(@order.fulfillment_type)} class="size-4" />
          <span>{OrderHelpers.fulfillment_label(@order.fulfillment_type)}</span>
          <span :if={queue_courier(@order, @delivery)}>{queue_courier(@order, @delivery)}</span>
        </div>
        <div class="orders-card-deadline">
          <time
            :if={@status not in [:accepted, :preparing, :ready, :delivering]}
            datetime={DateTime.to_iso8601(@deadline)}
          >
            {gettext("due %{time}", time: OrderHelpers.local_time(@deadline, @timezone))}
          </time>
          <OrderClock.order_clock
            order={@order}
            status={@status}
            delivery_minutes={@delivery_minutes}
            timezone={@timezone}
          />
          <.acceptance_deadline order={@order} timezone={@timezone} />
        </div>
      </header>
      <section class="orders-card-summary">
        <div class="orders-card-client">
          <.customer order={@order} compact />
        </div>
        <p
          :if={@order.fulfillment_type == :delivery and @address not in ["", "—"]}
          class="orders-card-address"
        >
          <.icon name="hero-map-pin" class="size-4 shrink-0" />
          <span>{@address}</span>
        </p>
        <p :if={@order.comment not in [nil, ""]} class="orders-card-comment">{@order.comment}</p>
        <details
          :if={@order.items != []}
          id={"#{@id}-products"}
          class="orders-card-products"
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary>
            <.icon name="hero-shopping-bag" class="size-4" />
            <span>Состав · {Enum.reduce(@order.items, 0, &(&1.quantity + &2))}</span>
            <.icon name="hero-chevron-down" class="orders-card-products-chevron size-4" />
          </summary>
          <ul class="orders-card-product-list">
            <li :for={item <- @order.items}>
              <span class="orders-card-product-name">
                <strong>{item.quantity}×</strong>
                <.icon :if={item.gift} name="hero-gift" class="size-3.5 text-success" />
                <span>{item.title}</span>
                <small :for={name <- Delivest.Oms.OrderItem.modifier_names(item)}>+ {name}</small>
              </span>
              <span>{OrderHelpers.money(item.price * item.quantity)}</span>
            </li>
          </ul>
        </details>
      </section>
      <p
        :if={@status == :cancelled and CancelReasons.description(@order)}
        id={"order-cancel-reason-#{@order.id}"}
        class="orders-card-cancellation"
      >
        {CancelReasons.description(@order)}
      </p>
      <p
        :if={@crm_managed and (visible_crm_alert?(@order) or Crm.cash_closed?(@order))}
        class="orders-card-error"
      >
        {if Crm.cash_closed?(@order),
          do: SyncState.cash_closed_alert(@current_branch.name, @order.crm.status == "failed"),
          else: @order.crm.alert}
      </p>
      <footer class="orders-card-footer">
        <div class="orders-card-status">
          <.status_control
            order={@order}
            delivery={@delivery}
            current_staff={@current_staff}
            last={@last}
            crm_managed={@crm_managed}
            part={:state}
          />
          <span :if={channel_cancel_unseen?(@order, @last)} class="orders-card-error">
            {gettext("Cancelled by %{channel}", channel: Channels.name(@order.source))}
          </span>
        </div>
        <div class="orders-card-actions">
          <.status_control
            order={@order}
            delivery={@delivery}
            current_staff={@current_staff}
            last={@last}
            crm_managed={@crm_managed}
            part={:next}
          />
          <.status_control
            order={@order}
            delivery={@delivery}
            current_staff={@current_staff}
            last={@last}
            crm_managed={@crm_managed}
            part={:secondary}
          />
          <.link
            id={"order-open-#{@order.id}"}
            data-order-open
            patch={~p"/staff/b/#{@current_branch}/orders/#{@order.id}?#{@return_query}"}
            class="staff-button staff-button-outline staff-button-sm"
          >{gettext("More details")}</.link>
          <button
            :if={Identity.can?(@current_staff, "orders.delete")}
            type="button"
            phx-click="delete_click"
            phx-value-id={@order.id}
            class="staff-button staff-button-ghost staff-icon-button staff-button-sm"
            title={gettext("Delete Order")}
            aria-label={gettext("Delete Order")}
          >
            <.icon name="hero-trash" class="size-4" />
          </button>
        </div>
      </footer>
      <ol
        id={"order-history-#{@order.id}"}
        class="orders-card-history"
        aria-label={gettext("Order history")}
      >
        <li class="orders-card-history-created">
          <span class="orders-card-history-dot bg-info" />
          <span>Создан</span>
          <time datetime={DateTime.to_iso8601(@order.inserted_at)}>{OrderHelpers.local_time(
            @order.inserted_at,
            @timezone
          )}</time>
        </li>
        <li
          :for={transition <- @history}
          id={"order-transition-#{transition.id}"}
          class={transition.reverted_at && "line-through opacity-60"}
          title={
            transition.revert_reason &&
              gettext("Reverted: %{reason}", reason: transition.revert_reason)
          }
        >
          <span class={["orders-card-history-dot", OrderHelpers.status_dot(transition.to)]} />
          <span>{OrderHelpers.status_label(transition.to)}</span>
          <time datetime={DateTime.to_iso8601(transition.inserted_at)}>{OrderHelpers.local_time(
            transition.inserted_at,
            @timezone
          )}</time>
        </li>
      </ol>
    </article>
    """
  end

  defp visible_crm_alert?(order),
    do: Crm.alert?(order) and not Delivest.Integrations.Crm.SilencePoller.legacy_alert?(order)

  defp prepare(assigns) do
    crm_managed = Crm.effective_managed?(assigns.order)
    delivery = Couriers.current(assigns.order)
    address = OrderHelpers.format_address(assigns.order.address)

    customer? =
      assigns.order.customer_phone not in [nil, ""] or
        assigns.order.customer_name not in [nil, ""] or assigns.order.client_id != nil

    fulfillment? =
      (assigns.order.fulfillment_type == :delivery and address not in ["", "—"]) or
        courier_info(channel_detail(assigns.order, "courier")) != nil or
        channel_detail(assigns.order, "feedback") not in [nil, %{}] or
        assigns.order.cook_by != nil or assigns.order.comment not in [nil, ""]

    assign(assigns,
      crm_managed: crm_managed,
      timezone: LocalTime.timezone(assigns.current_branch),
      review_due:
        StaleOrderWorker.review_due?(assigns.order, Map.get(assigns.current_branch, :info)),
      address: address,
      show_customer: customer?,
      show_fulfillment: fulfillment?,
      printing: assigns.printing || Delivest.Printing.settings(assigns.current_branch.id),
      status: assigns.order.status,
      delivery: delivery,
      yandex_claim: yandex_claim(assigns.order, delivery),
      history: history(assigns.order),
      promise_form:
        to_form(
          %{
            "at" =>
              LocalTime.input(assigns.order.promised_delivery_at, assigns.order.branch_id) || "",
            "reason" => ""
          },
          as: :promise
        ),
      last: last_transition(assigns.order),
      crm_retry_at:
        if(crm_managed and assigns.crm_retry_at == :lookup,
          do: Crm.next_retry_at(assigns.order),
          else: assigns.crm_retry_at
        )
    )
  end

  defp card_body(assigns) do
    ~H"""
    <article
      id={@id}
      data-capability-revision={@capability_revision}
      class={[
        "@container bg-base-100 rounded-box border shadow-sm overflow-hidden transition-colors",
        @status == :created && "border-info ring-2 ring-info/30",
        @status != :created && "border-base-200"
      ]}
    >
      <header class={[
        "order-card-header rounded-t-box px-3 sm:px-4 py-2.5 border-b border-base-200 flex flex-wrap items-center gap-x-3 gap-y-1.5",
        if(@status == :created, do: "bg-info/10", else: "bg-base-200/40")
      ]}>
        <span :if={@status == :created} class="relative flex size-2.5">
          <span class="absolute inline-flex size-full animate-ping rounded-full bg-info opacity-75" />
          <span class="relative inline-flex size-2.5 rounded-full bg-info" />
        </span>
        <details
          :if={@printing.kitchen_enabled or @printing.customer_enabled}
          class="order-card-printer relative"
        >
          <summary
            data-slot="dropdown-menu-trigger"
            aria-haspopup="menu"
            aria-controls={"#{@id}-print-menu"}
            aria-expanded="false"
            phx-mounted={JS.ignore_attributes(["aria-expanded"])}
            class="staff-button staff-button-ghost staff-button-xs staff-icon-button"
            aria-label={gettext("Print Order")}
            title={gettext("Print Order")}
          >
            <.icon name="hero-printer" class="size-4" />
          </summary>
          <.action_menu_content
            id={"#{@id}-print-menu"}
            aria-label={gettext("Print Order")}
            class="order-card-print-menu rounded-box border border-base-300 bg-base-100 p-1 shadow-lg"
          >
            <a
              :if={@printing.kitchen_enabled}
              id={"print-kitchen-#{@order.id}"}
              href={~p"/staff/b/#{@current_branch}/printing/kitchen/#{@order.id}/print"}
              target="_blank"
              rel="noopener"
              class="block rounded-field px-3 py-2 text-sm hover:bg-base-200"
            >{gettext("Print kitchen ticket")}</a>
            <a
              :if={@printing.kitchen_enabled}
              href={~p"/staff/b/#{@current_branch}/printing/kitchen/#{@order.id}?download=1"}
              class="block rounded-field px-3 py-2 text-sm hover:bg-base-200"
            >{gettext("Download kitchen ticket PDF")}</a>
            <a
              :if={@printing.customer_enabled}
              id={"print-customer-#{@order.id}"}
              href={~p"/staff/b/#{@current_branch}/printing/customer/#{@order.id}/print"}
              target="_blank"
              rel="noopener"
              class="block rounded-field px-3 py-2 text-sm hover:bg-base-200"
            >{gettext("Print order sheet")}</a>
            <a
              :if={@printing.customer_enabled}
              href={~p"/staff/b/#{@current_branch}/printing/customer/#{@order.id}?download=1"}
              class="block rounded-field px-3 py-2 text-sm hover:bg-base-200"
            >{gettext("Download order sheet PDF")}</a>
          </.action_menu_content>
        </details>
        <span
          :if={@expanded}
          class="order-card-chip staff-badge staff-badge-sm staff-badge-ghost gap-1 font-medium"
        >
          <.icon name={fulfillment_icon(@order.fulfillment_type)} class="size-3.5" />
          {OrderHelpers.fulfillment_label(@order.fulfillment_type)}
        </span>
        <span
          :if={@expanded and @review_due}
          id={"order-review-#{@order.id}"}
          class="order-card-chip staff-badge staff-badge-sm staff-badge-warning gap-1"
        >
          <.icon name="hero-exclamation-triangle" class="size-3.5" /> Проверить после закрытия
        </span>
        <span :if={@expanded} class="text-xs text-base-content/50 tabular-nums">
          {OrderHelpers.order_time_in_zone(@order.inserted_at, @timezone)}
        </span>
        <OrderClock.order_clock
          :if={@expanded}
          order={@order}
          status={@status}
          delivery_minutes={@delivery_minutes}
          timezone={@timezone}
        />
        <.acceptance_deadline :if={@expanded} order={@order} timezone={@timezone} />
        <.status_control
          :if={@expanded}
          order={@order}
          delivery={@delivery}
          current_staff={@current_staff}
          last={@last}
          crm_managed={@crm_managed}
          part={:heading}
        />
        <OrderClock.kitchen_clock
          :if={@status == :preparing and @last != nil}
          order={@order}
          since={@last.inserted_at}
        />
        <div class="ml-auto text-right leading-tight">
          <p class="font-mono font-bold text-base whitespace-nowrap">
            {OrderHelpers.money(@order.total_amount)}
          </p>
          <p
            :if={@order.discount_amount > 0}
            class="font-mono text-[11px] text-base-content/50 line-through"
          >
            {OrderHelpers.money(@order.subtotal_amount)}
          </p>
          <p
            :if={@order.delivery_amount > 0}
            id={"order-delivery-#{@order.id}"}
            class="text-[11px] text-base-content/60 whitespace-nowrap"
          >
            {gettext("incl. delivery %{amount}", amount: OrderHelpers.money(@order.delivery_amount))}
          </p>
        </div>
      </header>

      <div
        :if={(@expanded and @show_customer) or @show_fulfillment or @order.items != []}
        class={[
          "order-card-overview grid gap-3 text-sm",
          if(@expanded,
            do: "p-4 sm:p-5 @3xl:grid-cols-2",
            else: "px-3 py-2.5 sm:px-4 @3xl:grid-cols-[minmax(0,1fr)_minmax(0,1.4fr)_minmax(0,1.2fr)]"
          )
        ]}
      >
        <div
          :if={@expanded and @show_customer}
          class="order-card-overview-section"
        >
          <h3 :if={@expanded} class="order-card-section-title">{gettext("Client")}</h3>
          <.customer order={@order} />
        </div>
        <div :if={@show_fulfillment} class="order-card-overview-section">
          <h3 :if={@expanded} class="order-card-section-title">{gettext("Fulfillment")}</h3>
          <.fulfillment
            order={@order}
            address={@address}
            can_check_code={
              @status not in [:completed, :cancelled] and
                Identity.can?(@current_staff, "orders.update")
            }
          />
        </div>
        <div
          :if={@order.items != []}
          class={["order-card-overview-section", @expanded && "@3xl:col-span-2"]}
        >
          <h3 :if={@expanded} class="order-card-section-title">{gettext("Products")}</h3>
          <.items order={@order} expanded={@expanded} />
        </div>
      </div>

      <div
        :if={@order.fulfillment_type == :delivery and @status in [:accepted, :preparing, :ready]}
        id={"delivery-promise-#{@order.id}"}
        class="mx-3 sm:mx-4 mb-3 rounded-box border border-primary/20 bg-primary/5 p-3 text-sm"
      >
        <p :if={@order.promised_delivery_at} class="font-semibold">
          Подтверждённое вручение до {Calendar.strftime(
            LocalTime.local(@order.promised_delivery_at, @order.branch_id),
            "%d.%m %H:%M"
          )}
        </p>
        <p :if={is_nil(@order.promised_delivery_at)} class="text-base-content/70">
          Время вручения покупателю пока не подтверждено
        </p>
        <.form
          :if={Identity.can?(@current_staff, "orders.update")}
          for={@promise_form}
          id={"delivery-promise-form-#{@order.id}"}
          phx-submit="confirm_delivery_promise"
          class="mt-2 flex flex-wrap items-end gap-2"
        >
          <input type="hidden" name="order_id" value={@order.id} />
          <.input
            field={@promise_form[:at]}
            type="datetime-local"
            label="Вручим до (местное время)"
            required
          />
          <.input
            :if={@order.initial_promised_delivery_at}
            field={@promise_form[:reason]}
            type="text"
            label="Причина изменения"
            required
          />
          <button type="submit" class="staff-button staff-button-sm staff-button-primary">
            {if(@order.initial_promised_delivery_at,
              do: "Изменить обещание",
              else: "Подтвердить обещание"
            )}
          </button>
        </.form>
      </div>

      <.courier_panel
        :if={
          @delivery != nil or @yandex_claim != nil or
            (Couriers.assignable?(@order) and (@own_couriers_enabled or @estimable))
        }
        order={@order}
        delivery={@delivery}
        yandex_claim={@yandex_claim}
        couriers={@couriers}
        estimable={@estimable}
        own_couriers_enabled={@own_couriers_enabled}
        searchable={@expanded}
        can_manage={Identity.can?(@current_staff, "orders.update")}
      />

      <.courier_location
        :if={@positions && tracked?(@delivery)}
        order={@order}
        delivery={@delivery}
        positions={@positions}
        pickup={@pickup}
      />

      <p
        :if={@status == :cancelled and CancelReasons.description(@order)}
        id={"order-cancel-reason-#{@order.id}"}
        class="mx-3 sm:mx-4 mb-3 rounded-box bg-error/10 px-3 py-2 text-sm text-error"
      >
        <.icon name="hero-x-circle" class="size-4" />
        {CancelReasons.description(@order)}
      </p>

      <div
        :if={channel_cancel_unseen?(@order, @last)}
        id={"order-channel-cancel-#{@order.id}"}
        class="mx-3 sm:mx-4 mb-3 flex flex-wrap items-center gap-2 rounded-box border border-error/40 bg-error/10 px-3 py-2 text-sm text-error"
      >
        <.icon name="hero-bell-alert" class="size-4" />
        <span class="font-semibold">
          {gettext("Cancelled by %{channel}", channel: Channels.name(@order.source))}
        </span>
        <button
          id={"order-acknowledge-cancel-#{@order.id}"}
          type="button"
          class="staff-button staff-button-danger staff-button-xs ml-auto"
          phx-click="acknowledge_cancel"
          phx-value-id={@order.id}
        >
          {gettext("Got it")}
        </button>
      </div>

      <p
        :if={@crm_managed and Crm.manual_cancel_required?(@order)}
        id={"order-crm-cancel-#{@order.id}"}
        class="mx-3 sm:mx-4 mb-3 rounded-box bg-error/10 px-3 py-2 text-sm font-semibold text-error"
      >
        <.icon name="hero-exclamation-triangle" class="size-4" />
        {gettext("Cancelled in %{channel}. Cancel order %{number} in %{crm} manually",
          channel: Channels.name(@order.source),
          number: @order.crm.external_number || @order.crm.external_id,
          crm: crm_name(@order)
        )}
      </p>

      <div
        :if={@crm_managed and (visible_crm_alert?(@order) or Crm.cash_closed?(@order))}
        id={"order-crm-alert-#{@order.id}"}
        class="mx-3 sm:mx-4 mb-3 space-y-2 rounded-box bg-error/10 px-3 py-2 text-sm text-error"
      >
        <p class="font-semibold">
          <.icon name="hero-exclamation-triangle" class="size-4" />
          {if Crm.cash_closed?(@order),
            do: SyncState.cash_closed_alert(@current_branch.name, @order.crm.status == "failed"),
            else: @order.crm.alert}
        </p>
        <p :if={Crm.cash_closed?(@order) and @crm_retry_at} id={"order-crm-retry-at-#{@order.id}"}>
          {gettext("Next Frontpad attempt: %{time} (%{zone})",
            time:
              @crm_retry_at |> LocalTime.local(@order.branch_id) |> Calendar.strftime("%d.%m %H:%M"),
            zone: LocalTime.timezone(@order.branch_id)
          )}
        </p>
        <p :if={Crm.cash_closed?(@order) and @order.crm.status == "pending" and !@crm_retry_at}>
          {gettext("Automatic Frontpad retry is not scheduled")}
        </p>
        <form
          :if={@order.crm.status == "unknown"}
          id={"order-crm-exists-#{@order.id}"}
          phx-submit="crm_alert"
          class="flex flex-wrap items-center gap-2"
        >
          <input type="hidden" name="order_id" value={@order.id} />
          <input type="hidden" name="action" value="exists" />
          <input
            type="text"
            name="number"
            class="staff-input staff-input-xs w-32 text-base-content"
            placeholder={gettext("Order number in the CRM")}
          />
          <button
            type="submit"
            class="staff-button staff-button-danger staff-button-xs staff-button-outline"
          >
            {gettext("The order is in the CRM")}
          </button>
        </form>
        <form
          :if={@order.crm.status == "unknown"}
          id={"order-crm-resend-form-#{@order.id}"}
          phx-submit="crm_alert"
          class="space-y-2"
        >
          <input type="hidden" name="order_id" value={@order.id} />
          <input type="hidden" name="action" value="resend" />
          <label class="flex items-start gap-2 text-xs">
            <input
              type="checkbox"
              name="confirmed"
              value="true"
              required
              class="staff-checkbox staff-checkbox-xs"
            />
            <span>{gettext("I checked the CRM and confirmed this order does not exist there.")}</span>
          </label>
          <button
            id={"order-crm-resend-#{@order.id}"}
            type="submit"
            class="staff-button staff-button-danger staff-button-xs"
          >
            {gettext("Send again")}
          </button>
        </form>
        <button
          :if={@order.crm.status != "unknown" and !Crm.cash_closed?(@order)}
          id={"order-crm-acknowledge-#{@order.id}"}
          type="button"
          class="staff-button staff-button-danger staff-button-xs"
          phx-click="crm_alert"
          phx-value-id={@order.id}
          phx-value-action="acknowledge"
        >
          {gettext("Got it")}
        </button>
      </div>

      <form
        :if={
          @crm_managed and
            (@order.crm.status == "failed" or
               (@order.crm.status == "pending" and Crm.alert?(@order) and
                  !Crm.cash_closed?(@order))) and
            Identity.can?(@current_staff, "orders.update")
        }
        id={"order-crm-retry-unsent-#{@order.id}"}
        phx-submit="crm_alert"
        class="mx-3 sm:mx-4 mb-3 rounded-box bg-warning/10 px-3 py-2"
      >
        <input type="hidden" name="order_id" value={@order.id} />
        <input type="hidden" name="action" value="retry_unsent" />
        <button type="submit" class="staff-button staff-button-warning staff-button-xs">
          {gettext("Send this order after checking the route")}
        </button>
      </form>

      <footer class="order-card-footer px-3 sm:px-4 py-2.5 border-t border-base-200 flex flex-wrap items-center gap-2">
        <span
          :if={@expanded and (@order.checkout_platform || @order.source != "app")}
          id={"order-source-#{@order.id}"}
          class="order-card-chip staff-badge staff-badge-sm staff-badge-outline"
        >
          {source_label(@order)}
        </span>
        <.status_control
          order={@order}
          delivery={@delivery}
          current_staff={@current_staff}
          last={@last}
          crm_managed={@crm_managed}
          part={:secondary}
        />
        <form
          :if={@editable_payment}
          id={"order-payment-#{@order.id}"}
          phx-change="update_payment"
          phx-value-order-id={@order.id}
        >
          <.input
            id={"order-payment-method-#{@order.id}"}
            name="payment_method"
            type="select"
            class="staff-select-sm font-medium"
            aria-label={gettext("Payment")}
            value={@order.payment_method}
            options={[{gettext("Cash"), :cash}, {gettext("Card Offline"), :card_offline}]}
          />
        </form>
        <span
          :if={not @editable_payment}
          class="order-card-chip staff-badge staff-badge-sm staff-badge-outline"
        >
          {if @order.payment_method == :online,
            do: gettext("Online"),
            else: OrderHelpers.payment_label(@order.payment_method)}
        </span>
        <.payment_badge :if={@expanded} order={@order} />
        <span
          :for={promotion <- @order.promotions}
          class="order-card-chip staff-badge staff-badge-success staff-badge-sm whitespace-nowrap"
          title={promotion.name}
        >
          <.icon name="hero-receipt-percent" class="size-3.5" />
          {promotion.code || promotion.name}
          <span :if={promotion.discount > 0}>−{promotion.discount}</span>
        </span>
        <div class="ml-auto flex items-center gap-1">
          <.link
            :if={
              not @crm_managed and Identity.can?(@current_staff, "orders.create") and
                Identity.can?(@current_staff, "orders.update")
            }
            navigate={~p"/staff/b/#{@current_branch}/orders/#{@order.id}/edit?#{@return_query}"}
            class="staff-button staff-button-ghost staff-button-sm staff-icon-button"
            title={gettext("Edit Order")}
          >
            <.icon name="hero-pencil-square" class="size-5" />
          </.link>
          <button
            :if={Identity.can?(@current_staff, "orders.delete")}
            type="button"
            phx-click="delete_click"
            phx-value-id={@order.id}
            class="staff-button staff-button-ghost staff-button-sm staff-icon-button text-error hover:bg-error/10"
            title={gettext("Delete Order")}
          >
            <.icon name="hero-trash" class="size-5" />
          </button>
        </div>
      </footer>

      <div
        :if={@expanded && @order.idempotency_key}
        id={"order-operation-#{@order.id}"}
        class="order-card-detail-section px-3 sm:px-4 py-2 text-sm"
      >
        <span class="font-medium">Идентификатор операции</span>
        <code class="break-all font-mono">{@order.idempotency_key}</code>
      </div>
      <.payments :if={@expanded} order={@order} />
      <.receipts order={@order} current_staff={@current_staff} expanded={@expanded} />

      <section :if={@history != []} class={@expanded && "order-card-detail-section"}>
        <h3 :if={@expanded} class="order-card-section-title">{gettext("Order history")}</h3>
        <.history_table
          :if={@expanded}
          order={@order}
          history={@history}
          timezone={@timezone}
          branch={@current_branch}
        />
        <ol
          :if={!@expanded}
          id={"order-history-#{@order.id}"}
          class="px-3 sm:px-4 py-2 border-t border-base-200 flex flex-wrap gap-x-4 gap-y-1 text-xs text-base-content/60"
          aria-label={gettext("Order history")}
        >
          <li
            :for={transition <- @history}
            id={"order-transition-#{transition.id}"}
            class={[
              "flex flex-wrap items-center gap-1",
              transition.reverted_at && "line-through opacity-60"
            ]}
            title={
              transition.revert_reason &&
                gettext("Reverted: %{reason}", reason: transition.revert_reason)
            }
          >
            <span class={["size-1.5 rounded-full", OrderHelpers.status_dot(transition.to)]} />
            <span class="font-medium text-base-content/80">
              {OrderHelpers.status_label(transition.to)}
            </span>
            <span class="tabular-nums">{OrderHelpers.local_time(transition.inserted_at, @timezone)}</span>
          </li>
        </ol>
      </section>
    </article>
    """
  end

  defp history_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table
        id={"order-history-#{@order.id}"}
        class="staff-table staff-table-xs"
        aria-label={gettext("Order history")}
      >
        <thead>
          <tr>
            <th scope="col">{gettext("Time")}</th>
            <th scope="col">Событие</th>
            <th scope="col">{gettext("Who handled the order")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={transition <- @history} id={"order-transition-#{transition.id}"}>
            <td class="tabular-nums">
              {OrderHelpers.order_time_in_zone(transition.inserted_at, @timezone)}
            </td>
            <td>
              <span class={transition.reverted_at && "line-through opacity-60"}>
                {OrderHelpers.status_label(transition.to)}
              </span>
              <p :if={transition.revert_reason} class="text-base-content/70">
                {gettext("Reverted: %{reason}", reason: transition.revert_reason)}
              </p>
              <p
                :if={
                  transition.source == :staff and transition.to in [:delivering, :completed] and
                    transition.reason
                }
                class="text-base-content/70"
              >
                {transition.reason}
              </p>
            </td>
            <td>{actor_label(@order, transition)}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp queue_payment_method(:online), do: gettext("Online")
  defp queue_payment_method(method), do: OrderHelpers.payment_label(method)

  defp queue_courier(_order, %{courier: %{name: name, login: login}}), do: name || login

  defp queue_courier(order, _delivery) do
    case courier_info(channel_detail(order, "courier")) do
      %{"name" => name} -> name
      _other -> nil
    end
  end

  defp acceptance_deadline(assigns) do
    ~H"""
    <span
      :if={@order.status == :created and accept_by(@order)}
      id={"order-accept-by-#{@order.id}"}
      class={[
        "order-card-chip staff-badge staff-badge-sm",
        if(overdue?(accept_by(@order)), do: "staff-badge-error", else: "staff-badge-warning")
      ]}
    >
      <.icon
        name={if(overdue?(accept_by(@order)), do: "hero-exclamation-circle", else: "hero-clock")}
        class="size-3.5"
      />
      {if overdue?(accept_by(@order)),
        do:
          gettext("%{minutes} min late",
            minutes: max(1, div(DateTime.diff(DateTime.utc_now(), accept_by(@order)) + 59, 60))
          ),
        else:
          gettext("Confirm by %{time}", time: OrderHelpers.local_time(accept_by(@order), @timezone))}
    </span>
    """
  end

  defp payment_badge(%{order: %{payments: payments}} = assigns) when is_list(payments) do
    assigns = assign(assigns, balance: Payments.balance(assigns.order.total_amount, payments))

    ~H"""
    <span
      id={"order-balance-#{@order.id}"}
      class={["order-card-chip staff-badge staff-badge-sm", balance_badge(@balance)]}
    >
      <.icon :if={@balance == :paid} name="hero-check-circle" class="size-3.5" />
      {balance_label(@balance)}
    </span>
    """
  end

  defp payment_badge(assigns), do: ~H""

  defp payments(%{order: %{payments: [_ | _]}} = assigns) do
    ~H"""
    <section class="order-card-detail-section">
      <h3 class="order-card-section-title">{gettext("Payment")}</h3>
      <div class="overflow-x-auto">
        <table
          id={"order-payments-#{@order.id}"}
          class="staff-table staff-table-xs"
          aria-label={gettext("Payment")}
        >
          <thead>
            <tr>
              <th scope="col">{gettext("Payment method")}</th>
              <th scope="col" class="text-right">{gettext("Amount")}</th>
              <th scope="col">{gettext("Status")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={payment <- @order.payments} id={"payment-#{payment.id}"}>
              <td>
                <p class="font-medium">{method_label(payment.method)}</p>
                <p :if={payment.paid_at} class="text-base-content/65 tabular-nums">
                  {OrderHelpers.order_time(payment.paid_at, @order.branch_id)}
                </p>
              </td>
              <td class="text-right tabular-nums">
                <p class="whitespace-nowrap">{Delivest.Money.format(payment.amount)}</p>
                <p
                  :if={payment.cash_given && payment.cash_given > payment.amount}
                  class="text-base-content/65"
                >
                  Сдача {Delivest.Money.format(payment.cash_given - payment.amount)}
                </p>
              </td>
              <td>
                <span class={["staff-badge staff-badge-xs", payment_status_badge(payment.status)]}>
                  {payment_status_label(payment.status)}
                </span>
                <p
                  :for={refund <- payment.refunds}
                  class={["mt-1", refund.status != :failed && "text-error"]}
                >
                  {gettext("refund %{amount}", amount: Delivest.Money.format(refund.amount))}
                </p>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  defp payments(assigns), do: ~H""

  defp balance_label(:paid), do: gettext("Paid")
  defp balance_label(:partially_paid), do: gettext("Partially paid")
  defp balance_label(:unpaid), do: gettext("Not paid")
  defp balance_label(:refunded), do: gettext("Refunded")
  defp balance_label(:overpaid), do: gettext("Overpaid")

  defp balance_badge(:paid), do: "staff-badge-success"
  defp balance_badge(:partially_paid), do: "staff-badge-warning"
  defp balance_badge(:unpaid), do: "staff-badge-ghost"
  defp balance_badge(_balance), do: "staff-badge-error"

  defp method_label(:cash), do: gettext("Cash")
  defp method_label(:card), do: gettext("Card")
  defp method_label(:online), do: gettext("Online")
  defp method_label(:sbp), do: gettext("SBP")
  defp method_label(:certificate), do: gettext("Certificate")
  defp method_label(:aggregator), do: gettext("Aggregator")

  defp payment_status_label(:pending), do: gettext("Awaiting payment")
  defp payment_status_label(:authorized), do: gettext("Authorized")
  defp payment_status_label(:paid), do: gettext("Paid")
  defp payment_status_label(:failed), do: gettext("Failed")
  defp payment_status_label(:cancelled), do: gettext("Cancelled")

  defp payment_status_badge(:paid), do: "staff-badge-success"
  defp payment_status_badge(:pending), do: "staff-badge-ghost"
  defp payment_status_badge(:authorized), do: "staff-badge-info"
  defp payment_status_badge(_status), do: "staff-badge-error"

  defp receipts(%{order: %{receipts: [_ | _]}} = assigns) do
    ~H"""
    <section class={@expanded && "order-card-detail-section"}>
      <h3 :if={@expanded} class="order-card-section-title">{gettext("Receipts")}</h3>
      <div class="overflow-x-auto">
        <table
          id={"order-receipts-#{@order.id}"}
          class="staff-table staff-table-xs"
          aria-label={gettext("Receipts")}
        >
          <thead>
            <tr>
              <th scope="col">{gettext("Receipt")}</th>
              <th scope="col" class="text-right">{gettext("Amount")}</th>
              <th scope="col">{gettext("Status")}</th>
              <th scope="col">{gettext("Actions")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={receipt <- @order.receipts} id={"receipt-#{receipt.id}"}>
              <td class="font-medium">{receipt_kind(receipt.kind)}</td>
              <td class="text-right tabular-nums whitespace-nowrap">
                {Delivest.Money.format(receipt.amount)}
              </td>
              <td>
                <span class={["staff-badge staff-badge-xs", receipt_badge(receipt.status)]}>
                  {receipt_status(receipt.status)}
                </span>
                <p
                  :if={receipt.status == :fail}
                  class="mt-1 text-error break-words"
                  title={receipt.error}
                >
                  {receipt.error}
                </p>
              </td>
              <td>
                <div class="flex flex-wrap gap-1">
                  <a
                    :if={Receipt.ofd_url(receipt)}
                    href={Receipt.ofd_url(receipt)}
                    target="_blank"
                    rel="noopener"
                    class="staff-link"
                  >
                    {gettext("Receipt")}
                  </a>
                  <button
                    :if={
                      receipt.status == :fail and not retried?(@order.receipts, receipt) and
                        Identity.can?(@current_staff, "finance.receipts_retry")
                    }
                    type="button"
                    phx-click="retry_receipt"
                    phx-disable-with={gettext("Saving…")}
                    phx-value-id={receipt.id}
                    class="staff-button staff-button-ghost staff-button-xs"
                  >
                    {gettext("Retry")}
                  </button>
                  <button
                    :if={
                      receipt.kind == :sell and receipt.status == :fail and
                        not retried?(@order.receipts, receipt) and
                        Identity.admin_staff?(@current_staff)
                    }
                    type="button"
                    phx-click="correct_receipt"
                    phx-value-id={receipt.id}
                    class="staff-button staff-button-ghost staff-button-xs text-error"
                  >
                    {gettext("Correction")}
                  </button>
                  <button
                    :if={
                      receipt.kind == :sell and receipt.status == :done and
                        not refunded?(@order.receipts, receipt) and
                        Identity.can?(@current_staff, "finance.receipts_refund")
                    }
                    type="button"
                    phx-click="refund_receipt"
                    phx-value-id={receipt.id}
                    class="staff-button staff-button-ghost staff-button-xs text-error"
                  >
                    {gettext("Issue a refund")}
                  </button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  defp receipts(assigns), do: ~H""

  defp receipt_kind(:sell), do: gettext("Sale receipt")
  defp receipt_kind(:sell_refund), do: gettext("Refund receipt")
  defp receipt_kind(_kind), do: gettext("Correction receipt")

  defp receipt_status(:pending), do: gettext("Sending")
  defp receipt_status(:wait), do: gettext("Processing")
  defp receipt_status(:done), do: gettext("Issued")
  defp receipt_status(:fail), do: gettext("Failed")

  defp receipt_badge(:done), do: "staff-badge-success"
  defp receipt_badge(:fail), do: "staff-badge-error"
  defp receipt_badge(_status), do: "staff-badge-warning"

  defp retried?(receipts, receipt),
    do:
      Enum.any?(
        receipts,
        &(&1.id != receipt.id and same_chain?(&1, receipt) and &1.stage == receipt.stage and
            &1.status != :fail and DateTime.compare(&1.inserted_at, receipt.inserted_at) != :lt)
      )

  defp same_chain?(other, receipt),
    do: other.kind == receipt.kind or (receipt.kind == :sell and other.kind == :sell_correction)

  defp refunded?(receipts, receipt),
    do: Enum.any?(receipts, &(&1.refund_of_id == receipt.id and &1.status != :fail))

  defp fulfillment_icon(:delivery), do: "hero-truck"
  defp fulfillment_icon(:pickup), do: "hero-shopping-bag"
  defp fulfillment_icon(_type), do: "hero-building-storefront"

  attr :order, :map, required: true
  attr :compact, :boolean, default: false

  defp customer(assigns) do
    assigns =
      assign(assigns,
        phone:
          OrderHelpers.format_phone(
            assigns.order.customer_phone,
            assigns.order.customer_phone_ext
          ),
        name: assigns.order.customer_name
      )

    ~H"""
    <div class="min-w-0 flex items-start gap-2">
      <.icon :if={!@compact} name="hero-user" class="size-4 mt-0.5 shrink-0 text-base-content/40" />
      <button
        :if={@phone || @name || @order.client_id}
        id={"order-customer-#{@order.id}"}
        type="button"
        phx-click={JS.push_focus() |> JS.push("show_customer", value: %{id: @order.id})}
        class="min-w-0 text-left hover:text-primary hover:underline"
      >
        <span :if={@name} class="block truncate font-medium">{@name}</span>
        <span :if={@phone} class="block whitespace-nowrap font-mono text-xs font-semibold">{@phone}</span>
        <span :if={!(@phone || @name)} class="italic text-base-content/50">
          {gettext("Open client card")}
        </span>
      </button>
      <p :if={!(@phone || @name || @order.client_id)} class="italic text-base-content/50">
        {gettext("Customer not specified")}
      </p>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :can_check_code, :boolean, default: false
  attr :address, :string, required: true

  defp fulfillment(assigns) do
    courier = channel_detail(assigns.order, "courier")

    assigns =
      assign(assigns,
        courier: courier_info(courier),
        courier_eta: courier_eta(courier),
        feedback: channel_detail(assigns.order, "feedback")
      )

    ~H"""
    <div class="min-w-0 space-y-1.5">
      <p
        :if={@order.fulfillment_type == :delivery and @address not in ["", "—"]}
        class="flex gap-1.5 text-base-content/80"
      >
        <.icon name="hero-map-pin" class="size-4 shrink-0 text-base-content/40" />
        <span class="break-words">{@address}</span>
      </p>
      <p
        :if={@courier}
        id={"order-courier-#{@order.id}"}
        class="flex flex-wrap items-center gap-x-1.5 text-base-content/80"
      >
        <.icon name="hero-truck" class="size-4 shrink-0 text-base-content/40" />
        <span>{gettext("Courier")}: {@courier["name"]}</span>
        <a
          :if={@courier["phone"]}
          href={"tel:#{@courier["phone"]}"}
          class="font-mono hover:text-primary"
        >
          {@courier["phone"]}
        </a>
        <span
          :if={@courier["status"] == "arrived_to_source"}
          class="staff-badge staff-badge-sm staff-badge-success"
        >
          {gettext("at the restaurant")}
        </span>
        <span
          :if={@courier["status"] != "arrived_to_source" and @courier_eta}
          class="text-base-content/60"
        >
          {gettext("arrives by %{time}", time: OrderHelpers.local_time(@courier_eta))}
        </span>
      </p>
      <form
        :if={@courier != nil and @can_check_code and @order.source == "yandex_eda"}
        id={"order-courier-code-#{@order.id}"}
        phx-submit="courier_code"
        class="flex items-center gap-1.5"
      >
        <input type="hidden" name="order-id" value={@order.id} />
        <input
          type="text"
          name="code"
          inputmode="numeric"
          autocomplete="off"
          placeholder={gettext("Courier code")}
          aria-label={gettext("Courier code")}
          class="staff-input staff-input-xs w-32 font-mono"
        />
        <button type="submit" class="staff-button staff-button-xs" phx-disable-with="…">
          {gettext("Check the code")}
        </button>
      </form>
      <p
        :if={@feedback}
        id={"order-feedback-#{@order.id}"}
        class="flex flex-wrap items-center gap-x-1.5 text-base-content/80"
      >
        <.icon name="hero-star-solid" class="size-4 shrink-0 text-warning" />
        <span class="font-medium">{gettext("Review")}: {@feedback["rating"]}/5</span>
        <span
          :for={text <- [@feedback["predefined_comment"], @feedback["comment"]]}
          :if={text not in [nil, ""]}
          class="text-base-content/60 break-words"
        >
          {text}
        </span>
      </p>
      <p :if={@order.cook_by} class="flex gap-1.5 text-base-content/80">
        <.icon name="hero-clock" class="size-4 shrink-0 text-base-content/40" />
        {gettext("Prepare by:")} {@order.cook_by
        |> LocalTime.local(@order.branch_id)
        |> Calendar.strftime("%d.%m %H:%M")}
      </p>
      <p
        :if={@order.comment not in [nil, ""]}
        class="flex gap-1.5 rounded-box bg-warning/15 px-2.5 py-1.5 text-base-content"
      >
        <.icon name="hero-chat-bubble-left" class="size-4 shrink-0 text-warning" />
        <span class="break-words">{@order.comment}</span>
      </p>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :expanded, :boolean, required: true

  defp items(%{expanded: true} = assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table class="order-detail-items staff-table staff-table-xs" aria-label={gettext("Products")}>
        <thead>
          <tr>
            <th scope="col">{gettext("Products")}</th>
            <th scope="col" class="text-right">{gettext("Quantity")}</th>
            <th scope="col" class="text-right">{gettext("Total")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={item <- @order.items} id={"order-item-#{item.id}"}>
            <td class="min-w-0 break-words">
              {item.title}
              <span :if={item.gift} class="staff-badge staff-badge-success staff-badge-xs">
                <.icon name="hero-gift" class="size-3" /> {gettext("Gift")}
              </span>
              <p
                :for={name <- Delivest.Oms.OrderItem.modifier_names(item)}
                class="text-xs text-base-content/65"
              >
                + {name}
              </p>
            </td>
            <td class="text-right tabular-nums">{item.quantity}</td>
            <td class="text-right font-mono tabular-nums whitespace-nowrap">
              {OrderHelpers.money(item.price * item.quantity)}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp items(assigns) do
    assigns = assign(assigns, hidden_count: max(length(assigns.order.items) - 3, 0))

    ~H"""
    <ul class="order-card-items min-w-0 space-y-1">
      <li :for={item <- Enum.take(@order.items, 3)} class="flex justify-between gap-2">
        <span class="flex min-w-0 items-center gap-1 text-base-content/90">
          <span class="shrink-0 font-mono font-bold">{item.quantity}×</span>
          <.icon :if={item.gift} name="hero-gift" class="size-3.5 shrink-0 text-success" />
          <span class="truncate" title={item.title}>{item.title}</span>
        </span>
        <span class="font-mono text-xs text-base-content/60 shrink-0 pt-0.5">
          {OrderHelpers.money(item.price * item.quantity)}
        </span>
      </li>
      <li :if={@hidden_count > 0} class="text-xs text-base-content/60">
        {ngettext("%{count} more item", "%{count} more items", @hidden_count)}
      </li>
    </ul>
    """
  end

  attr :order, :map, required: true
  attr :current_staff, :map, required: true
  attr :delivery, :map, default: nil
  attr :last, :map, default: nil
  attr :crm_managed, :boolean, required: true
  attr :part, :atom, required: true

  defp status_control(assigns) do
    %{order: order, current_staff: staff} = assigns
    # The card already resolved the integration gate. Domain actions recheck the saved order.
    control_order = if assigns.crm_managed, do: order, else: %{order | crm: nil}
    next = if assigns.crm_managed, do: nil, else: NextStep.for_order(control_order, staff)

    tracked_step? =
      assigns.delivery != nil and order.fulfillment_type == :delivery and
        match?({to, _} when to in [:delivering, :completed], next)

    assigns =
      assign(assigns,
        next: if(tracked_step?, do: nil, else: next),
        manual_step:
          if(tracked_step? and Identity.can?(staff, "orders.update"), do: elem(next, 0)),
        can_cancel:
          not assigns.crm_managed and OrderFlow.can?(control_order, :cancelled, {:staff, staff}),
        can_revert:
          assigns.last != nil and OrderFlow.can_revert?(staff, order) and
            not Couriers.handed_over?(order)
      )

    ~H"""
    <span
      :if={@part in [:state, :heading]}
      id={"order-status-#{@order.id}"}
      class={[
        "order-card-chip staff-badge staff-badge-sm border font-medium",
        OrderHelpers.status_color(@order.status)
      ]}
    >
      {if @order.awaiting_payment,
        do: gettext("Awaiting payment"),
        else: OrderHelpers.status_label(@order.status)}
    </span>
    <.crm_state :if={@crm_managed and @part in [:state, :heading]} order={@order} />
    <DelivestWeb.GatewayNote.order_gateway_note
      :if={@crm_managed and @part in [:state, :heading]}
      order={@order}
      name={crm_name(@order)}
    />
    <button
      :if={@next && @part in [:next, :heading]}
      type="button"
      id={"order-next-#{@order.id}"}
      class="staff-button staff-button-sm staff-button-primary"
      phx-click="advance"
      phx-value-order-id={@order.id}
      phx-value-to={elem(@next, 0)}
      phx-disable-with={gettext("Saving…")}
    >
      <.icon name="hero-arrow-right-circle" class="size-4" /> {elem(@next, 1)}
    </button>
    <details :if={@manual_step && @part in [:next, :heading]} class="w-full">
      <summary class="staff-button staff-button-sm staff-button-outline">
        {manual_delivery_label(@manual_step)}
      </summary>
      <form
        id={"order-manual-delivery-#{@order.id}"}
        phx-submit="confirm_delivery_step"
        class="mt-2 flex flex-wrap items-end gap-2"
      >
        <input type="hidden" name="order_id" value={@order.id} />
        <input type="hidden" name="delivery_id" value={@delivery.id} />
        <input type="hidden" name="to" value={@manual_step} />
        <label>
          <span class="block text-sm">{gettext("Reason for manual confirmation")}</span>
          <input
            type="text"
            name="reason"
            class="staff-input staff-input-sm"
            required
            maxlength="300"
          />
        </label>
        <button type="submit" class="staff-button staff-button-sm staff-button-primary">{gettext(
          "Confirm"
        )}</button>
      </form>
    </details>
    <button
      :if={@can_cancel and @part == :secondary}
      type="button"
      id={"order-cancel-#{@order.id}"}
      class="staff-button staff-button-sm staff-button-ghost text-error hover:bg-error/10"
      phx-click="cancel_click"
      phx-value-order-id={@order.id}
    >
      <.icon name="hero-x-circle" class="size-4" /> {gettext("Cancel")}
    </button>
    <button
      :if={@can_revert and @part == :secondary}
      type="button"
      id={"order-revert-#{@order.id}"}
      class="staff-button staff-button-sm staff-button-ghost staff-icon-button"
      phx-click="revert_click"
      phx-value-order-id={@order.id}
      title={gettext("Revert to «%{status}»", status: OrderHelpers.status_label(@last.from))}
    >
      <.icon name="hero-arrow-uturn-left" class="size-4" />
    </button>
    """
  end

  attr :order, :map, required: true
  attr :delivery, :map, default: nil
  attr :yandex_claim, :map, default: nil
  attr :couriers, :list, default: []
  attr :estimable, :boolean, default: false
  attr :own_couriers_enabled, :boolean, default: false
  attr :searchable, :boolean, default: false
  attr :can_manage, :boolean, default: false

  defp courier_panel(assigns) do
    assigns =
      assign(assigns,
        assignable: assigns.can_manage and Couriers.assignable?(assigns.order),
        courier_id: assigns.delivery && assigns.delivery.courier_id,
        cancel_price: Couriers.cancel_pending(assigns.order)
      )

    ~H"""
    <div
      id={"order-delivery-panel-#{@order.id}"}
      class="mx-3 sm:mx-4 mb-3 flex flex-wrap items-center gap-2 rounded-box border border-base-200 bg-base-200/40 px-3 py-2 text-sm"
    >
      <.icon name="hero-truck" class="size-4 text-base-content/50" />
      <span
        :if={is_nil(@yandex_claim)}
        id={"order-delivery-state-#{@order.id}"}
        class={["staff-badge staff-badge-sm font-medium", delivery_badge(@delivery)]}
      >
        {delivery_label(@delivery)}
      </span>
      <span :if={@delivery && @delivery.courier} class="font-medium">
        {@delivery.courier.name || @delivery.courier.login}
      </span>
      <.yandex_courier
        :if={@yandex_claim}
        delivery={@yandex_claim}
        show_contact={@order.status not in [:completed, :cancelled]}
      />
      <span
        :if={is_nil(@delivery) and provider_failed?(@order)}
        id={"order-delivery-failed-#{@order.id}"}
        class="text-xs text-error"
      >
        {gettext("Yandex Delivery did not take the last request")}
      </span>
      <div
        :if={@cancel_price}
        id={"order-paid-cancel-#{@order.id}"}
        class="basis-full flex flex-wrap items-center gap-2 text-error"
      >
        <.icon name="hero-exclamation-triangle" class="size-4" />
        {gettext("Cancelling the Yandex courier is paid: %{price}",
          price: Delivest.Money.format(@cancel_price)
        )}
        <button
          :if={@can_manage}
          type="button"
          id={"order-confirm-paid-cancel-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-danger"
          phx-click="request_paid_cancel"
          phx-value-order-id={@order.id}
        >
          {gettext("Confirm the paid cancel")}
        </button>
      </div>
      <div
        :if={
          @assignable and
            (@own_couriers_enabled or @estimable or
               (@delivery && @delivery.status == :assigned))
        }
        class="ml-auto flex flex-wrap items-center gap-2"
      >
        <button
          :if={is_nil(@delivery) and (@own_couriers_enabled or @estimable)}
          type="button"
          id={"order-find-courier-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-primary"
          phx-click="find_courier"
          phx-value-order-id={@order.id}
        >
          <.icon name="hero-magnifying-glass" class="size-3.5" /> {gettext("Find a courier")}
        </button>
        <button
          :if={@estimable and is_nil(@delivery)}
          type="button"
          id={"order-estimate-delivery-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-ghost"
          phx-click="estimate_delivery"
          phx-value-order-id={@order.id}
        >
          <.icon name="hero-calculator" class="size-3.5" /> {gettext("Estimate delivery")}
        </button>
        <form
          :if={
            @own_couriers_enabled and @couriers != [] and
              (is_nil(@delivery) or @delivery.status != :picked_up)
          }
          id={"order-assign-courier-#{@order.id}"}
          class="staff-combobox-field min-w-0"
          phx-change="assign_courier"
          phx-value-order-id={@order.id}
        >
          <select
            id={"order-courier-select-#{@order.id}"}
            name="courier_id"
            class="staff-select staff-select-xs"
            aria-label={gettext("Assign a courier")}
          >
            <option value="" disabled selected={is_nil(@courier_id)}>
              {gettext("Assign a courier")}
            </option>
            <option
              :for={courier <- @couriers}
              value={courier.id}
              selected={courier.id == @courier_id}
            >
              {courier.name || courier.login}
            </option>
          </select>
          <div
            :if={@searchable}
            id={"order-courier-combobox-#{@order.id}"}
            phx-hook="StaffSelectCombobox"
            phx-update="ignore"
            data-module={~p"/assets/js/shadcn_combobox.js"}
            data-select={"order-courier-select-#{@order.id}"}
            data-label={gettext("Assign a courier")}
            data-empty={gettext("Nothing found")}
          />
        </form>
        <button
          :if={@delivery && @delivery.status == :assigned}
          type="button"
          id={"order-unassign-courier-#{@order.id}"}
          class="staff-button staff-button-xs staff-button-ghost text-error hover:bg-error/10"
          phx-click="unassign_courier"
          phx-value-order-id={@order.id}
        >
          {gettext("Remove the courier")}
        </button>
      </div>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :delivery, :map, required: true
  attr :positions, :list, required: true
  attr :pickup, :map, default: nil

  defp courier_location(assigns) do
    assigns =
      assign(assigns,
        position: Enum.find(assigns.positions, &(&1.id == assigns.delivery.courier_id))
      )

    ~H"""
    <div id={"order-courier-location-#{@order.id}"} class="mx-3 sm:mx-4 mb-3 space-y-1">
      <p :if={is_nil(@position)} class="text-xs text-base-content/60">
        {gettext(
          "The courier location is not known: the courier page is closed or the location is off"
        )}
      </p>
      <LocationComponents.location_age :if={@position} at={@position.at} />
      <LocationComponents.couriers_map
        :if={@position}
        id={"order-courier-map-#{@order.id}"}
        from={@pickup}
        to={located(@order.address)}
        positions={[@position]}
        courier_id={@delivery.courier_id}
        class="h-56"
      />
    </div>
    """
  end

  defp tracked?(%{provider: :staff, status: status}), do: status in [:assigned, :picked_up]
  defp tracked?(_delivery), do: false

  defp located(%{latitude: lat, longitude: lng} = address) when is_float(lat) and is_float(lng),
    do: address

  defp located(_address), do: nil

  attr :delivery, :map, required: true
  attr :show_contact, :boolean, required: true

  defp yandex_courier(assigns) do
    assigns =
      assign(assigns,
        details: assigns.delivery.details || %{},
        returning: YandexDelivery.returning?(assigns.delivery)
      )

    ~H"""
    <span
      id={"order-yandex-claim-state-#{@delivery.order_id}"}
      class="staff-badge staff-badge-sm staff-badge-ghost"
    >
      {gettext("Yandex claim: %{status}", status: yandex_claim_label(@details["status"]))}
    </span>
    <span
      :if={@show_contact and @details["performer"]}
      id={"order-yandex-courier-#{@delivery.order_id}"}
    >
      <span class="font-medium">{@details["performer"]["name"]}</span>
      <span :if={@details["performer"]["car"]} class="text-base-content/60">
        · {@details["performer"]["car"]}
      </span>
    </span>
    <a
      :if={@show_contact and @details["phone"]}
      href={"tel:#{@details["phone"]}"}
      class="staff-link staff-link-hover inline-flex items-center gap-1"
    >
      <.icon name="hero-phone" class="size-3.5" /> {courier_phone(@details["phone"])}
    </a>
    <span
      :if={eta = @show_contact && point_eta(@details)}
      id={"order-yandex-eta-#{@delivery.order_id}"}
    >
      {gettext("arrives by %{time}", time: OrderHelpers.local_time(eta))}
    </span>
    <span :if={@details["price"]} class="text-base-content/60">
      {@details["price"]} ₽
    </span>
    <a
      :if={@show_contact and @details["tracking_url"]}
      href={@details["tracking_url"]}
      target="_blank"
      rel="noopener"
      class="staff-link staff-link-primary"
    >
      {gettext("Tracking")}
    </a>
    <span
      :if={@show_contact and @returning and @details["status"] != "returned_finish"}
      id={"order-yandex-returning-#{@delivery.order_id}"}
      class="staff-badge staff-badge-sm staff-badge-error"
    >
      {gettext("The courier is bringing the order back")}
    </span>
    """
  end

  defp manual_delivery_label(:delivering), do: gettext("Confirm pickup manually")
  defp manual_delivery_label(:completed), do: gettext("Confirm delivery manually")

  defp yandex_claim(_order, %{provider: :yandex} = delivery), do: delivery

  defp yandex_claim(%{status: :completed, deliveries: deliveries}, nil)
       when is_list(deliveries) do
    case List.last(deliveries) do
      %{provider: :yandex} = delivery -> delivery
      _ -> nil
    end
  end

  defp yandex_claim(_order, _delivery), do: nil

  defp yandex_claim_label(status) do
    case YandexDelivery.state(status) do
      :searching -> gettext("Looking for a courier")
      :assigned -> gettext("Courier assigned")
      :picked_up -> gettext("Courier is on the way")
      :delivered -> gettext("Delivered")
      :lost -> gettext("Courier not found")
      :failed -> gettext("Delivery failed")
      :cancelled -> gettext("Cancelled")
      :returning -> gettext("Returning to the restaurant")
      :returned_finished -> gettext("Returned to the restaurant")
    end
  end

  defp courier_phone(phone) do
    case String.split(phone, ",,", parts: 2) do
      [number, ext] -> gettext("%{number} ext. %{ext}", number: number, ext: ext)
      [number] -> number
    end
  end

  defp provider_failed?(%{deliveries: deliveries}) when is_list(deliveries),
    do: match?(%{provider: :yandex, close_reason: :provider_error}, List.last(deliveries))

  defp provider_failed?(_order), do: false

  defp delivery_label(nil), do: gettext("No courier yet")

  defp delivery_label(%{status: :searching, provider: :yandex}),
    do: gettext("Looking for a Yandex courier")

  defp delivery_label(%{status: :searching}), do: gettext("Looking for a courier")
  defp delivery_label(%{status: :assigned}), do: gettext("Courier assigned")
  defp delivery_label(%{status: :picked_up}), do: gettext("Courier is on the way")

  defp delivery_badge(nil), do: "staff-badge-ghost"
  defp delivery_badge(%{status: :searching}), do: "staff-badge-warning"
  defp delivery_badge(%{status: :assigned}), do: "staff-badge-info"
  defp delivery_badge(%{status: :picked_up}), do: "staff-badge-success"

  attr :order, :map, required: true

  defp crm_state(assigns) do
    ~H"""
    <span id={"order-crm-state-#{@order.id}"} class="text-xs text-base-content/60">
      CRM:
      <%= case @order.crm.status do %>
        <% "sent" -> %>
          <span :if={@order.crm.external_number} class="font-mono font-bold">
            #{@order.crm.external_number}
          </span>
        <% "failed" -> %>
          <span class="text-error font-bold uppercase">{gettext("error")}</span>
        <% status -> %>
          {status || gettext("sending")}
      <% end %>
    </span>
    <span
      :if={unmapped_crm_code(@order)}
      id={"order-unmapped-#{@order.id}"}
      class="staff-badge staff-badge-warning staff-badge-sm"
      title={gettext("Set this code in the branch %{crm} settings", crm: crm_name(@order))}
    >
      {gettext("%{crm} status %{code} is not mapped",
        crm: crm_name(@order),
        code: unmapped_crm_code(@order)
      )}
    </span>
    """
  end

  defp history(%{transitions: transitions}) when is_list(transitions), do: transitions
  defp history(_order), do: []

  defp last_transition(order) do
    order
    |> history()
    |> Enum.reject(& &1.reverted_at)
    |> List.last()
    |> case do
      %{to: to} = transition when to == order.status -> transition
      _other -> nil
    end
  end

  defp channel_cancel_unseen?(%{status: :cancelled, cancel_acknowledged_at: nil}, %{
         source: :channel
       }),
       do: true

  defp channel_cancel_unseen?(_order, _last), do: false

  defp actor_label(_order, %{staff: %{} = staff}), do: staff.name || staff.login
  defp actor_label(order, %{source: :crm}), do: crm_name(order)
  defp actor_label(order, %{source: :channel}), do: Channels.name(order.source)
  defp actor_label(_order, %{source: :courier}), do: gettext("Courier")
  defp actor_label(_order, %{source: :delivery}), do: gettext("Yandex Delivery")
  defp actor_label(_order, %{source: :system}), do: gettext("System")
  defp actor_label(_order, %{source: :client}), do: gettext("Customer")
  defp actor_label(_order, _transition), do: "—"

  defp unmapped_crm_code(%{crm: %{remote_status: nil, remote_status_code: code}})
       when is_binary(code),
       do: code

  defp unmapped_crm_code(_order), do: nil

  defp channel_detail(%{channel: %{details: details}}, key) when is_map(details), do: details[key]
  defp channel_detail(_order, _key), do: nil

  defp accept_by(order), do: OrderConfirmation.accept_by(order)

  defp courier_info(%{"courier" => %{"name" => name} = courier}) when is_binary(name),
    do: courier

  defp courier_info(_courier), do: nil

  defp courier_eta(%{"maxPlaceArrivalTime" => value}) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> datetime
      _error -> nil
    end
  end

  defp courier_eta(_courier), do: nil

  defp point_eta(%{"point_eta" => value}) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> datetime
      _error -> nil
    end
  end

  defp point_eta(_details), do: nil

  defp overdue?(datetime), do: DateTime.compare(datetime, DateTime.utc_now()) == :lt

  defp source_label(%{checkout_platform: :android}), do: "Android"
  defp source_label(%{checkout_platform: :web}), do: "Веб"
  defp source_label(%{source: "staff"}), do: gettext("Admin")
  defp source_label(%{source: "pos"}), do: gettext("POS")
  defp source_label(%{source: "app"}), do: nil

  defp source_label(%{source: source}) do
    if Delivest.Oms.OrderSource.valid?(source), do: Channels.name(source)
  end

  defp crm_name(%{crm: %{provider: provider}}) do
    case Crm.provider_name(provider) do
      {:error, _reason} -> provider
      name -> name
    end
  end

  defp crm_name(_order), do: "CRM"
end
