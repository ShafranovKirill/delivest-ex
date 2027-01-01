defmodule DelivestWeb.Client.Order.OrderController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  require Logger

  alias Delivest.Mobile.Session
  alias Delivest.Checkout
  alias Delivest.OrderHistory
  alias Delivest.Oms.Order
  alias DelivestWeb.Helpers.{ApiError, CookieHelper}
  alias DelivestWeb.Schemas.ErrorSchemas
  alias DelivestWeb.Schemas.ErrorSchemas.ErrorResponse

  alias DelivestWeb.Schemas.OrderSchemas.{
    ActiveOrdersResponse,
    ClientOrdersResponse,
    CreateOrderRequest,
    OrderRecoveryResponse,
    OrderResponse,
    PaymentLinkResponse
  }

  operation(:create,
    summary: "Создать заказ",
    description:
      "Создаёт заказ по cart_id и branch_id. Повтор с тем же Idempotency-Key возвращает созданный заказ.",
    tags: ["Orders"],
    parameters: [
      idempotency_key: [
        in: :header,
        name: "Idempotency-Key",
        schema: %OpenApiSpex.Schema{type: :string, format: :uuid},
        required: false,
        description: "UUID ключ одного оформления для владельца и филиала"
      ]
    ],
    request_body: {"Создание заказа", "application/json", CreateOrderRequest},
    responses: [
      ok: {"Созданный заказ", "application/json", OrderResponse},
      unauthorized: {"Требуется вход", "application/json", ErrorResponse},
      conflict: {"Ключ уже использован с другим запросом", "application/json", ErrorResponse},
      unprocessable_entity:
        {"Ошибка создания заказа", "application/json", ErrorSchemas.checkout_error_schema()},
      bad_gateway: {"Сервис оплаты недоступен", "application/json", ErrorResponse},
      service_unavailable: {"На витрине технические работы", "application/json", ErrorResponse},
      too_many_requests: {"Слишком много запросов", "application/json", ErrorResponse}
    ]
  )

  def create(conn, params) do
    session_id = CookieHelper.get_cookie(conn, "session_id")

    analytics_guest_id =
      case DelivestWeb.AnalyticsIdentity.guest_id(conn) do
        {:ok, id} -> id
        :error -> nil
      end

    mobile_session = conn.assigns[:mobile_session]

    with {:ok, key} <- idempotency_key(conn),
         :ok <- validate_android_checkout(conn, mobile_session, key),
         {:ok, order, confirmation_url} <-
           Checkout.create(
             params,
             conn.assigns.current_client,
             session_id,
             key,
             analytics_guest_id,
             mobile_session
           ) do
      render(conn, :create, order: order, confirmation_url: confirmation_url)
    else
      {:error, reason} -> render_error(conn, reason)
      {:error, _step, reason} -> render_error(conn, reason)
    end
  end

  defp validate_android_checkout(conn, session, key) do
    cond do
      get_req_header(conn, "x-delivest-app-id") == [] -> :ok
      is_nil(session) -> {:error, :client_auth_required}
      is_nil(key) -> {:error, :invalid_idempotency_key}
      true -> :ok
    end
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [] ->
        {:ok, nil}

      [value] when byte_size(value) == 36 ->
        Ecto.UUID.cast(value)
        |> case do
          {:ok, key} -> {:ok, key}
          :error -> {:error, :invalid_idempotency_key}
        end

      [_value] ->
        {:error, :invalid_idempotency_key}

      _ ->
        {:error, :invalid_idempotency_key}
    end
  end

  operation(:active,
    summary: "Активные заказы",
    description:
      "Без scope сохраняется прежняя выборка недавних заказов. " <>
        "scope=all возвращает страницу всех незавершённых заказов владельца.",
    tags: ["Orders"],
    parameters: [
      scope: [in: :query, type: :string, description: "all включает выборку по состоянию"],
      limit: [in: :query, type: :integer, description: "Размер страницы 1–100, по умолчанию 25"],
      cursor: [in: :query, type: :string, description: "next_cursor предыдущей страницы"]
    ],
    responses: [ok: {"Активные заказы", "application/json", ActiveOrdersResponse}]
  )

  def active(conn, %{"scope" => "all"} = params) do
    session_id = CookieHelper.get_cookie(conn, "session_id")
    limit = active_page_size(params["limit"])

    page =
      OrderHistory.active_page(
        session_id,
        client_id(conn.assigns.current_client),
        limit,
        params["cursor"]
      )

    render(conn, :index, page: page)
  end

  def active(conn, _params) do
    session_id = CookieHelper.get_cookie(conn, "session_id")
    orders = OrderHistory.active(session_id, client_id(conn.assigns.current_client))
    render(conn, :active, orders: orders)
  end

  defp active_page_size(value) when is_binary(value) do
    case Integer.parse(value) do
      {size, ""} when size in 1..100 -> size
      _ -> 25
    end
  end

  defp active_page_size(_), do: 25

  operation(:recovery,
    summary: "Найти результат оформления в Android",
    description:
      "Возвращает ID заказа по исходному ключу оформления и филиалу в действующей Android-сессии владельца. Заказ и оплата не меняются.",
    tags: ["Orders"],
    security: [%{"bearer" => []}],
    parameters: [
      branch_id: [
        in: :query,
        schema: %OpenApiSpex.Schema{type: :string, format: :uuid},
        required: true
      ],
      "x-delivest-app-id": [
        in: :header,
        schema: %OpenApiSpex.Schema{type: :string, format: :uuid},
        required: true
      ],
      idempotency_key: [
        in: :header,
        name: "Idempotency-Key",
        schema: %OpenApiSpex.Schema{type: :string, format: :uuid},
        required: true
      ]
    ],
    responses: [
      ok: {"Найден исходный заказ", "application/json", OrderRecoveryResponse},
      unauthorized: {"Недействительная сессия устройства", "application/json", ErrorResponse},
      not_found: {"Заказ не найден", "application/json", ErrorResponse}
    ]
  )

  def recovery(conn, params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with %Session{} = session <- conn.assigns[:mobile_session],
         branch_id when is_binary(branch_id) and byte_size(branch_id) == 36 <- params["branch_id"],
         {:ok, key} when is_binary(key) <- idempotency_key(conn),
         id when is_binary(id) <- Checkout.recover_android_order(session, branch_id, key) do
      json(conn, %{data: %{id: id}})
    else
      _ -> ApiError.send_error(conn, :not_found, :order_not_found, "Order not found")
    end
  end

  operation(:show,
    summary: "Заказ текущей сессии",
    description: "Возвращает конкретный заказ владельцу сессии или вошедшему клиенту.",
    tags: ["Orders"],
    parameters: [id: [in: :path, type: :string, description: "ID заказа"]],
    responses: [
      ok: {"Заказ", "application/json", OrderResponse},
      not_found: {"Заказ не найден", "application/json", ErrorResponse}
    ]
  )

  def show(conn, %{"id" => id}) do
    session_id = CookieHelper.get_cookie(conn, "session_id")

    case OrderHistory.get_for_owner(session_id, client_id(conn.assigns.current_client), id) do
      %Order{} = order -> render(conn, :create, order: order)
      nil -> ApiError.send_error(conn, :not_found, :order_not_found, "Order not found")
    end
  end

  operation(:cancel,
    summary: "Отменить заказ",
    description:
      "Только пока заказ в статусе created, без CRM и канала, оплата не онлайн. " <>
        "Дальше отмена — звонком в филиал.",
    tags: ["Orders"],
    parameters: [id: [in: :path, type: :string, description: "ID заказа"]],
    responses: [
      ok: {"Отменённый заказ", "application/json", OrderResponse},
      not_found: {"Заказ не найден", "application/json", ErrorResponse},
      unprocessable_entity: {"Заказ уже нельзя отменить", "application/json", ErrorResponse}
    ]
  )

  def cancel(conn, %{"id" => id}) do
    session_id = CookieHelper.get_cookie(conn, "session_id")

    case OrderHistory.cancel(session_id, client_id(conn.assigns.current_client), id) do
      {:ok, order} ->
        render(conn, :create, order: order)

      {:error, :not_found} ->
        ApiError.send_error(conn, :not_found, :order_not_found, "Order not found")

      {:error, _reason} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :order_not_cancellable,
          "The order can no longer be cancelled"
        )
    end
  end

  operation(:pay,
    summary: "Ссылка на оплату",
    description:
      "Для заказа, который ждёт онлайн-оплаты: возвращает страницу оплаты ЮKassa, " <>
        "чтобы клиент мог вернуться и оплатить.",
    tags: ["Orders"],
    request_body:
      {"Опциональный переход на обычную оплату после отменённой сохранённой попытки",
       "application/json",
       %OpenApiSpex.Schema{
         type: :object,
         properties: %{
           fallback_to_new_method: %OpenApiSpex.Schema{type: :boolean},
           retry_payment: %OpenApiSpex.Schema{type: :boolean}
         }
       }},
    parameters: [id: [in: :path, type: :string, description: "ID заказа"]],
    responses: [
      ok: {"Страница оплаты", "application/json", PaymentLinkResponse},
      no_content: "Ссылка на оплату не требуется",
      not_found: {"Заказ не найден", "application/json", ErrorResponse},
      unauthorized: {"Недействительный токен", "application/json", ErrorResponse},
      unprocessable_entity: {"Заказ не ждёт оплаты", "application/json", ErrorResponse},
      bad_gateway: {"Сервис оплаты недоступен", "application/json", ErrorResponse}
    ]
  )

  def pay(conn, %{"id" => id} = params) do
    session_id = CookieHelper.get_cookie(conn, "session_id")

    case OrderHistory.payment_link(
           session_id,
           client_id(conn.assigns.current_client),
           id,
           if(params["retry_payment"] == true,
             do: :retry,
             else: params["fallback_to_new_method"] == true
           )
         ) do
      {:ok, nil} ->
        send_resp(conn, :no_content, "")

      {:ok, url} ->
        json(conn, %{data: %{confirmation_url: url}})

      {:error, :not_found} ->
        ApiError.send_error(conn, :not_found, :order_not_found, "Order not found")

      {:error, :payment_retry_unavailable} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :payment_retry_unavailable,
          "Payment retry is unavailable"
        )

      {:error, :not_awaiting} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :order_not_awaiting_payment,
          "The order is not waiting for the payment"
        )

      {:error, _reason} ->
        render_error(conn, :payment_unavailable)
    end
  end

  operation(:index,
    summary: "Мои заказы",
    description:
      "Заказы авторизованного клиента, новые сначала. Без limit возвращает прежний список (до 50). " <>
        "С limit возвращает страницу и next_cursor для следующей страницы.",
    tags: ["Orders"],
    security: [%{"bearer" => []}],
    parameters: [
      limit: [
        in: :query,
        type: :integer,
        required: false,
        description: "Размер страницы от 1 до 50"
      ],
      cursor: [
        in: :query,
        type: :string,
        required: false,
        description: "Курсор предыдущей страницы; требует limit"
      ]
    ],
    responses: [
      ok: {"Заказы клиента", "application/json", ClientOrdersResponse},
      bad_request: {"Неверный limit или cursor", "application/json", ErrorResponse},
      unauthorized: {"Нужна авторизация", "application/json", ErrorResponse}
    ]
  )

  def index(conn, params) do
    case parse_order_page(params) do
      :legacy ->
        orders = OrderHistory.client_orders(conn.assigns.current_client.id, :all)
        render(conn, :index, orders: orders)

      {:ok, limit, cursor} ->
        page = OrderHistory.client_orders_page(conn.assigns.current_client.id, limit, cursor)
        render(conn, :index, page: page)

      :error ->
        ApiError.send_error(conn, :bad_request, :invalid_pagination, "Invalid limit or cursor")
    end
  end

  defp parse_order_page(%{"limit" => limit} = params) when is_binary(limit) do
    with {number, ""} <- Integer.parse(limit),
         true <- number in 1..50,
         {:ok, cursor} <- parse_order_cursor(Map.get(params, "cursor")) do
      {:ok, number, cursor}
    else
      _ -> :error
    end
  end

  defp parse_order_page(params) do
    if Map.has_key?(params, "limit") or Map.has_key?(params, "cursor"),
      do: :error,
      else: :legacy
  end

  defp parse_order_cursor(nil), do: {:ok, nil}

  defp parse_order_cursor(value) when is_binary(value) and byte_size(value) in 1..256 do
    with {:ok, decoded} <- Base.url_decode64(value, padding: false),
         true <- byte_size(decoded) <= 128,
         [at, id] <- String.split(decoded, "|", parts: 2),
         {:ok, date, 0} <- DateTime.from_iso8601(at),
         {:ok, uuid} <- Ecto.UUID.cast(id),
         true <- id == uuid do
      {:ok, {date, id}}
    else
      _ -> :error
    end
  end

  defp parse_order_cursor(_), do: :error

  defp client_id(nil), do: nil
  defp client_id(client), do: client.id

  defp render_error(conn, {:throttled, wait_ms}) do
    conn
    |> put_resp_header("retry-after", to_string(max(1, ceil(wait_ms / 1000))))
    |> ApiError.send_error(:too_many_requests, :too_many_requests, "Too many requests")
  end

  defp render_error(conn, %Ecto.Changeset{} = changeset) do
    ApiError.send_error(
      conn,
      :unprocessable_entity,
      :validation_failed,
      "Validation failed",
      ApiError.changeset_errors(changeset)
    )
  end

  defp render_error(conn, {:below_minimum, min_order}) do
    ApiError.send_error(
      conn,
      :unprocessable_entity,
      :delivery_below_minimum,
      "Delivery needs an order from #{min_order}",
      %{min_order: min_order}
    )
  end

  defp render_error(conn, {:branch_paused, status}) do
    ApiError.send_error(
      conn,
      :unprocessable_entity,
      :branch_paused,
      "The branch is not taking orders now",
      %{until: status.until, reason: status.reason}
    )
  end

  defp render_error(conn, :storefront_maintenance) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", "60")
    |> ApiError.send_error(
      :service_unavailable,
      :storefront_maintenance,
      "The storefront is temporarily unavailable for maintenance"
    )
  end

  defp render_error(conn, :branch_closed),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :branch_closed,
        "The branch is closed at the requested time"
      )

  defp render_error(conn, :cook_by_in_past),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :cook_by_in_past,
        "Choose a time in the future"
      )

  defp render_error(conn, :preorder_unavailable),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :preorder_unavailable,
        "Preorders are unavailable for this time"
      )

  defp render_error(conn, :cook_by_outside_hours),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :cook_by_outside_hours,
        "The branch is closed at the requested time"
      )

  defp render_error(conn, :payment_unavailable),
    do:
      ApiError.send_error(
        conn,
        :bad_gateway,
        :payment_unavailable,
        "The online payment is not available now; retry this order"
      )

  defp render_error(conn, :idempotency_conflict),
    do:
      ApiError.send_error(
        conn,
        :conflict,
        :idempotency_conflict,
        "Idempotency key already used with another request"
      )

  defp render_error(conn, :cart_changed),
    do:
      ApiError.send_error(
        conn,
        :conflict,
        :cart_changed,
        "The cart changed; refresh it before ordering"
      )

  defp render_error(conn, :payment_method_disabled),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :payment_method_disabled,
        "This payment method is not available at the branch"
      )

  defp render_error(conn, :outside_zones),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :delivery_outside_zones,
        "No delivery to this address"
      )

  defp render_error(conn, :no_coordinates),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :delivery_no_coordinates,
        "Pick the address on the map"
      )

  defp render_error(conn, :incomplete_delivery_address),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :incomplete_delivery_address,
        "Enter the street and house number"
      )

  defp render_error(conn, :address_by_operator_unavailable),
    do:
      ApiError.send_error(
        conn,
        :unprocessable_entity,
        :address_by_operator_unavailable,
        "The branch does not allow giving the address to the operator"
      )

  defp render_error(conn, :client_auth_required),
    do:
      ApiError.send_error(
        conn,
        :unauthorized,
        :client_auth_required,
        "Sign in to place the order"
      )

  defp render_error(conn, reason)
       when reason in [
              :saved_payment_methods_disabled,
              :saved_payment_method_not_found,
              :saved_payment_method_conflict,
              :expected_total_required,
              :payment_amount_changed
            ] do
    ApiError.send_error(conn, :unprocessable_entity, reason, Phoenix.Naming.humanize(reason))
  end

  defp render_error(conn, reason)
       when reason in [
              :branch_id_required,
              :branch_not_found,
              :cart_not_found,
              :cart_is_empty,
              :cart_already_ordered,
              :cart_branch_mismatch,
              :product_unavailable,
              :combo_requires_delivest,
              :client_blocked,
              :price_changed,
              :promo_gift_not_available,
              :fulfillment_unavailable,
              :promo_unavailable,
              :promo_certificate_invalid,
              :promo_certificate_changed,
              :promo_certificate_unavailable,
              :promo_certificate_incompatible,
              :points_unavailable,
              :insufficient_points,
              :points_over_limit,
              :invalid_idempotency_key
            ] do
    ApiError.send_error(conn, :unprocessable_entity, reason, Phoenix.Naming.humanize(reason))
  end

  defp render_error(conn, reason) do
    Logger.error("Order creation failed: #{inspect(reason)}")
    ApiError.send_error(conn, :unprocessable_entity, :order_failed, "Failed to create order")
  end
end
