defmodule DelivestWeb.Schemas.ErrorSchemas do
  alias OpenApiSpex.Schema

  defmodule ErrorResponse do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "ErrorResponse",
      description:
        "Ошибка API. `error` — стабильный машиночитаемый код, по нему клиент выбирает текст для пользователя.",
      type: :object,
      properties: %{
        error: %Schema{
          type: :string,
          example: "validation_failed",
          enum: [
            "bad_request",
            "branch_id_required",
            "branch_not_found",
            "document_not_found",
            "cart_not_found",
            "cart_is_empty",
            "cart_already_ordered",
            "cart_changed",
            "idempotency_conflict",
            "invalid_idempotency_key",
            "payment_unavailable",
            "cart_branch_mismatch",
            "product_unavailable",
            "combo_requires_delivest",
            "client_blocked",
            "quantity_limit_exceeded",
            "item_not_found",
            "validation_failed",
            "order_failed",
            "order_not_found",
            "order_not_cancellable",
            "too_many_requests",
            "unauthorized",
            "client_auth_required",
            "invalid_phone",
            "call_failed",
            "confirmation_not_found",
            "invalid_code",
            "invalid_refresh_token",
            "address_not_found",
            "internal_error",
            "price_changed",
            "delivery_below_minimum",
            "delivery_outside_zones",
            "branch_paused",
            "storefront_maintenance",
            "branch_closed",
            "cook_by_in_past",
            "cook_by_outside_hours",
            "preorder_unavailable",
            "fulfillment_unavailable",
            "delivery_no_coordinates",
            "incomplete_delivery_address",
            "promo_unavailable",
            "promo_certificate_invalid",
            "promo_certificate_changed",
            "promo_certificate_unavailable",
            "promo_certificate_incompatible",
            "promo_gift_not_available",
            "promo_gift_invalid",
            "points_unavailable",
            "insufficient_points",
            "points_over_limit",
            "promo_not_found",
            "promo_inactive",
            "promo_not_started",
            "promo_expired",
            "promo_exhausted",
            "promo_requires_client",
            "promo_client_limit",
            "promo_not_owner",
            "promo_code_used",
            "promo_code_required",
            "address_by_operator_unavailable",
            "address_suggestions_disabled",
            "address_suggestions_failed",
            "attempts_exhausted",
            "auth_disabled",
            "expected_total_required",
            "invalid_coordinates",
            "invalid_pagination",
            "invalid_subscription",
            "order_not_awaiting_payment",
            "payment_amount_changed",
            "payment_method_disabled",
            "payment_retry_unavailable",
            "saved_payment_method_conflict",
            "saved_payment_method_not_found",
            "saved_payment_methods_disabled"
          ]
        },
        message: %Schema{type: :string, example: "Validation failed"},
        details: %Schema{
          type: :object,
          nullable: true,
          description: "Дополнительные данные. Структура зависит от кода ошибки.",
          additionalProperties: true,
          example: %{customer_phone: ["must be in format +7XXXXXXXXXX"]}
        }
      },
      required: [:error, :message]
    })
  end

  defmodule CheckoutValidationDetails do
    require OpenApiSpex

    @nested %OpenApiSpex.Reference{"$ref": "#/components/schemas/CheckoutValidationDetails"}

    OpenApiSpex.schema(
      %{
        type: :object,
        description:
          "Ключи — имена полей. Ошибка поля содержит массив строк. Вложенный объект или список объектов содержит ошибки по своим полям.",
        additionalProperties: %Schema{
          anyOf: [
            %Schema{type: :array, items: %Schema{type: :string}},
            @nested,
            %Schema{type: :array, items: @nested}
          ]
        },
        example: %{customer_phone: ["must be in format +7XXXXXXXXXX"]}
      },
      struct?: false
    )
  end

  defmodule CheckoutValidationErrorResponse do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      type: :object,
      properties: %{
        error: %Schema{type: :string, enum: ["validation_failed"]},
        message: %Schema{type: :string},
        details: CheckoutValidationDetails
      },
      required: [:error, :message, :details]
    })
  end

  def checkout_error_schema do
    base = ErrorResponse.schema()
    code = base.properties.error

    properties = %{
      base.properties
      | error: %{code | enum: List.delete(code.enum, "validation_failed")}
    }

    other_errors = %{base | title: nil, "x-struct": nil, properties: properties}

    %Schema{oneOf: [CheckoutValidationErrorResponse, other_errors]}
  end
end
