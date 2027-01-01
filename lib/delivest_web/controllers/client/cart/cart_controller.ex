defmodule DelivestWeb.Client.Cart.CartController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Delivest.Checkout.Preview
  alias Delivest.Cart.Commands
  alias DelivestWeb.Helpers.{ApiError, CookieHelper}

  alias DelivestWeb.Schemas.CartSchemas.{
    AddItemRequest,
    CartContextRequest,
    CartResponse,
    PromoGiftChoiceRequest,
    PromoCodeRequest
  }

  alias DelivestWeb.Schemas.CartPreviewSchemas.{PreviewRequest, PreviewResponse}

  alias DelivestWeb.Schemas.ErrorSchemas.ErrorResponse
  alias OpenApiSpex.Schema

  operation(:show,
    summary: "Получить корзину пользователя",
    description: "Извлекает branch_id из query или кук и возвращает состав текущей корзины.",
    tags: ["Cart"],
    parameters: [
      force: [
        in: :query,
        schema: %Schema{type: :boolean, default: false},
        required: false,
        description: "Принудительно пересчитать и обновить кэш корзины"
      ],
      branch_id: [
        in: :query,
        schema: %Schema{type: :string, format: :uuid},
        required: false,
        description: "ID активного филиала"
      ]
    ],
    responses: [
      ok: {"Данные корзины", "application/json", CartResponse},
      unprocessable_entity: {"Ошибка создания корзины", "application/json", ErrorResponse}
    ]
  )

  def show(conn, params) do
    cart_opts = build_cart_opts(conn, params)

    with {:ok, cart_view} <-
           Commands.session_cart(
             cart_opts,
             current_client_id(conn),
             :create,
             pricing_context(conn)
           ) do
      render_cart(conn, cart_view)
    else
      {:error, _changeset} ->
        ApiError.send_error(conn, :unprocessable_entity, :bad_request, "Failed to create cart")
    end
  end

  operation(:preview,
    summary: "Предпросмотр итоговой суммы заказа",
    description:
      "Читает корзину владельца и рассчитывает баллы и доставку на одном снимке. " <>
        "При оформлении сервер повторно проверяет сумму и корзину.",
    tags: ["Cart"],
    parameters: [
      cart_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true]
    ],
    request_body: {"Параметры оформления", "application/json", PreviewRequest},
    responses: [
      ok: {"Предпросмотр", "application/json", PreviewResponse},
      not_found: {"Корзина не найдена", "application/json", ErrorResponse},
      unprocessable_entity: {"Способ получения недоступен", "application/json", ErrorResponse}
    ]
  )

  def preview(conn, %{"cart_id" => cart_id} = params) do
    case Preview.for_session(
           cart_id,
           session_id(conn),
           current_client_id(conn),
           params,
           pricing_context(conn)
         ) do
      {:ok, result} ->
        json(conn, %{data: result})

      {:error, :cart_not_found} ->
        cart_not_found(conn)

      {:error, reason} ->
        ApiError.send_error(conn, :unprocessable_entity, reason, Phoenix.Naming.humanize(reason))
    end
  end

  operation(:apply_promo_code,
    summary: "Применить промокод",
    description:
      "Проверяет промокод и прикрепляет его к корзине. Если условия акции ещё не выполнены, " <>
        "код сохраняется со статусом `pending` и применится автоматически, когда условия выполнятся.",
    tags: ["Cart"],
    parameters: [
      cart_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true]
    ],
    request_body: {"Промокод", "application/json", PromoCodeRequest},
    responses: [
      ok: {"Обновлённая корзина", "application/json", CartResponse},
      unprocessable_entity:
        {"Промокод не может быть применён", "application/json", ErrorResponse},
      not_found: {"Корзина не найдена", "application/json", ErrorResponse},
      too_many_requests: {"Слишком много попыток", "application/json", ErrorResponse}
    ]
  )

  def apply_promo_code(conn, %{"cart_id" => cart_id} = params) do
    with {:ok, cart_view} <-
           Commands.apply_code(
             cart_id,
             params["code"],
             session_id(conn),
             pricing_context(conn)
           ) do
      render_cart(conn, cart_view)
    else
      {:error, {:throttled, wait_ms}} ->
        conn
        |> put_resp_header("retry-after", to_string(max(1, ceil(wait_ms / 1000))))
        |> ApiError.send_error(:too_many_requests, :too_many_requests, "Too many requests")

      {:error, {:promo, reason}} ->
        promo_error(conn, reason)

      {:error, reason}
      when reason in [
             :promo_certificate_invalid,
             :promo_certificate_changed,
             :promo_certificate_unavailable,
             :promo_certificate_incompatible
           ] ->
        ApiError.send_error(conn, :unprocessable_entity, reason, Phoenix.Naming.humanize(reason))

      _ ->
        cart_not_found(conn)
    end
  end

  operation(:choose_promotion_gifts,
    summary: "Выбрать подарки по акции",
    tags: ["Cart"],
    parameters: [
      cart_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true],
      promotion_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true]
    ],
    request_body: {"Выбор подарков", "application/json", PromoGiftChoiceRequest},
    responses: [
      ok: {"Корзина", "application/json", CartResponse},
      not_found: {"Корзина или подарок недоступны", "application/json", ErrorResponse},
      unprocessable_entity: {"Некорректный выбор", "application/json", ErrorResponse}
    ]
  )

  def choose_promotion_gifts(
        conn,
        %{"cart_id" => cart_id, "promotion_id" => promotion_id} = params
      ) do
    with {:ok, view} <-
           Commands.choose_gifts(
             cart_id,
             promotion_id,
             params["product_ids"],
             session_id(conn),
             pricing_context(conn)
           ) do
      render_cart(conn, view)
    else
      {:error, {:promo, :gift_not_available}} ->
        ApiError.send_error(conn, :not_found, :promo_gift_not_available, "Gift is unavailable")

      {:error, {:promo, reason}} ->
        promo_error(conn, reason)

      _ ->
        cart_not_found(conn)
    end
  end

  operation(:remove_promo_code,
    summary: "Убрать промокод",
    tags: ["Cart"],
    parameters: [
      cart_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true]
    ],
    responses: [
      ok: {"Обновлённая корзина", "application/json", CartResponse},
      not_found: {"Корзина не найдена", "application/json", ErrorResponse}
    ]
  )

  def remove_promo_code(conn, %{"cart_id" => cart_id}) do
    with {:ok, cart_view} <-
           Commands.remove_code(cart_id, session_id(conn), pricing_context(conn)) do
      render_cart(conn, cart_view)
    else
      _ -> cart_not_found(conn)
    end
  end

  operation(:update_context,
    summary: "Обновить способ получения",
    description: "Способ получения влияет на условия акций, поэтому корзина пересчитывается.",
    tags: ["Cart"],
    parameters: [
      cart_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true]
    ],
    request_body: {"Контекст корзины", "application/json", CartContextRequest},
    responses: [
      ok: {"Обновлённая корзина", "application/json", CartResponse},
      unprocessable_entity: {"Некорректный способ получения", "application/json", ErrorResponse},
      not_found: {"Корзина не найдена", "application/json", ErrorResponse}
    ]
  )

  def update_context(conn, %{"cart_id" => cart_id} = params) do
    with {:ok, cart_view} <-
           Commands.set_fulfillment(
             cart_id,
             params["fulfillment_type"],
             session_id(conn),
             pricing_context(conn)
           ) do
      render_cart(conn, cart_view)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :validation_failed,
          "Validation failed",
          ApiError.changeset_errors(changeset)
        )

      _ ->
        cart_not_found(conn)
    end
  end

  operation(:add_item,
    summary: "Добавить товар в корзину",
    description: "Добавляет товар в корзину по cart_id и product_id.",
    tags: ["Cart"],
    parameters: [
      cart_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "UUID корзины"
      ],
      product_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "UUID товара"
      ]
    ],
    request_body: {"Количество и модификаторы", "application/json", AddItemRequest},
    responses: [
      ok: {"Обновленная корзина", "application/json", CartResponse},
      unprocessable_entity: {"Ошибка добавления товара", "application/json", ErrorResponse},
      not_found: {"Корзина не найдена", "application/json", ErrorResponse}
    ]
  )

  operation(:clear,
    summary: "Очистить корзину",
    description: "Удаляет все товары из указанной корзины.",
    tags: ["Cart"],
    parameters: [
      cart_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "UUID корзины"
      ]
    ],
    responses: [
      ok: {"Очищенная корзина", "application/json", CartResponse},
      not_found: {"Корзина не найдена", "application/json", ErrorResponse}
    ]
  )

  operation(:repeat,
    summary: "Повторить заказ",
    description:
      "Добавляет в корзину позиции прошлого заказа клиента. Недоступные сейчас товары пропускаются.",
    tags: ["Cart"],
    parameters: [
      cart_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true],
      order_id: [in: :path, schema: %Schema{type: :string, format: :uuid}, required: true]
    ],
    responses: [
      ok: {"Обновленная корзина", "application/json", CartResponse},
      not_found: {"Корзина или заказ не найдены", "application/json", ErrorResponse}
    ]
  )

  def repeat(conn, %{"cart_id" => cart_id, "order_id" => order_id}) do
    with {:ok, cart_view, report} <-
           Commands.repeat_for_session_with_report(
             cart_id,
             session_id(conn),
             current_client_id(conn),
             order_id,
             pricing_context(conn)
           ) do
      render(conn, :show, cart: cart_view, repeat: report)
    else
      {:error, :order_not_found} ->
        ApiError.send_error(conn, :not_found, :order_not_found, "Order not found")

      _ ->
        cart_not_found(conn)
    end
  end

  def clear(conn, %{"cart_id" => cart_id}) do
    with {:ok, cart_view} <-
           Commands.clear_cart_for_session(cart_id, session_id(conn), pricing_context(conn)) do
      render_cart(conn, cart_view)
    else
      _ -> cart_not_found(conn)
    end
  end

  defp add_cart_item(conn, cart_id, product_id, quantity, %{"stars" => true}) do
    Commands.add_star_item_for_session(
      cart_id,
      product_id,
      quantity,
      session_id(conn),
      current_client_id(conn),
      pricing_context(conn)
    )
  end

  defp add_cart_item(conn, cart_id, product_id, quantity, params),
    do:
      Commands.add_item_for_session(
        cart_id,
        product_id,
        quantity,
        params["modifiers"],
        session_id(conn),
        pricing_context(conn)
      )

  def add_item(conn, %{"cart_id" => cart_id, "product_id" => product_id} = params) do
    quantity =
      if is_integer(params["quantity"]) and params["quantity"] > 0,
        do: params["quantity"],
        else: 1

    with {:ok, _item, cart_view} <-
           add_cart_item(conn, cart_id, product_id, quantity, params) do
      render_cart(conn, cart_view)
    else
      {:error, :cart_not_found} ->
        cart_not_found(conn)

      {:error, :product_unavailable} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :product_unavailable,
          "Product is unavailable"
        )

      {:error, reason}
      when reason in [
             :modifier_unavailable,
             :modifiers_required,
             :modifiers_limit,
             :modifier_quantity
           ] ->
        ApiError.send_error(conn, :unprocessable_entity, reason, "Invalid modifiers")

      {:error, :quantity_limit_exceeded} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :quantity_limit_exceeded,
          "Quantity limit exceeded"
        )

      {:error, _changeset} ->
        ApiError.send_error(conn, :unprocessable_entity, :bad_request, "Failed to add item")
    end
  end

  operation(:replace_item,
    summary: "Заменить модификаторы одной единицы позиции",
    description:
      "Одна единица позиции с ключом `key` получает новый набор модификаторов. Если в позиции одна штука, она остаётся на месте в списке.",
    tags: ["Cart"],
    parameters: [
      cart_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "UUID корзины"
      ],
      product_id: [
        in: :path,
        schema: %Schema{type: :string},
        required: true,
        description: "`key` строки корзины"
      ]
    ],
    request_body: {"Новые модификаторы", "application/json", AddItemRequest},
    responses: [
      ok: {"Обновленная корзина", "application/json", CartResponse},
      unprocessable_entity: {"Ошибка замены", "application/json", ErrorResponse},
      not_found: {"Корзина или позиция не найдены", "application/json", ErrorResponse}
    ]
  )

  def replace_item(conn, %{"cart_id" => cart_id, "product_id" => key} = params) do
    with {:ok, cart_view} <-
           Commands.replace_item_for_session(
             cart_id,
             key,
             params["modifiers"],
             session_id(conn),
             pricing_context(conn)
           ) do
      render_cart(conn, cart_view)
    else
      {:error, :cart_not_found} ->
        cart_not_found(conn)

      {:error, :item_not_found} ->
        ApiError.send_error(conn, :not_found, :item_not_found, "Item not found in cart")

      {:error, :product_unavailable} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :product_unavailable,
          "Product is unavailable"
        )

      {:error, reason}
      when reason in [
             :modifier_unavailable,
             :modifiers_required,
             :modifiers_limit,
             :modifier_quantity
           ] ->
        ApiError.send_error(conn, :unprocessable_entity, reason, "Invalid modifiers")

      {:error, :quantity_limit_exceeded} ->
        ApiError.send_error(
          conn,
          :unprocessable_entity,
          :quantity_limit_exceeded,
          "Quantity limit exceeded"
        )

      _ ->
        ApiError.send_error(conn, :unprocessable_entity, :bad_request, "Failed to replace item")
    end
  end

  operation(:remove_item,
    summary: "Удалить товар из корзины",
    description: "Уменьшает количество товара на 1 или удаляет его полностью из корзины.",
    tags: ["Cart"],
    parameters: [
      cart_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "UUID корзины"
      ],
      product_id: [
        in: :path,
        schema: %Schema{type: :string},
        required: true,
        description: "UUID товара или `key` строки корзины"
      ],
      all: [
        in: :query,
        schema: %Schema{type: :boolean, default: false},
        required: false,
        description: "Удалить все единицы товара из корзины"
      ]
    ],
    responses: [
      ok: {"Обновленная корзина", "application/json", CartResponse},
      not_found: {"Корзина или товар не найдены", "application/json", ErrorResponse}
    ]
  )

  def remove_item(conn, %{"cart_id" => cart_id, "product_id" => product_id} = params) do
    opts =
      if Map.get(params, "all") in ["true", true] do
        [all: true]
      else
        []
      end

    with {:ok, _status, cart_view} <-
           Commands.remove_item_for_session(
             cart_id,
             product_id,
             opts,
             session_id(conn),
             pricing_context(conn)
           ) do
      render_cart(conn, cart_view)
    else
      {:error, :cart_not_found} ->
        cart_not_found(conn)

      _ ->
        ApiError.send_error(conn, :not_found, :item_not_found, "Item not found in cart")
    end
  end

  defp session_id(conn), do: CookieHelper.get_cookie(conn, "session_id")

  defp cart_not_found(conn) do
    ApiError.send_error(conn, :not_found, :cart_not_found, "Cart not found")
  end

  defp promo_error(conn, reason) do
    code = "promo_#{reason}"
    ApiError.send_error(conn, :unprocessable_entity, code, Phoenix.Naming.humanize(code))
  end

  defp current_client_id(%{assigns: %{current_client: %{id: id}}}), do: id
  defp current_client_id(_conn), do: nil

  defp render_cart(conn, %Delivest.Oms.CartView{} = view) do
    render(conn, :show, cart: view)
  end

  defp render_cart(conn, nil), do: render(conn, :show, cart: nil)

  defp pricing_context(conn) do
    [checkout_platform: if(conn.assigns[:mobile_session], do: :android, else: :web)]
  end

  defp build_cart_opts(conn, params) do
    session_id = CookieHelper.get_cookie(conn, "session_id")
    branch_id = params["branch_id"] || CookieHelper.get_cookie(conn, "active_branch_id")
    force? = Map.get(params, "force") in ["true", true]

    [session_id: session_id, branch_id: branch_id, force: force?]
  end
end
