defmodule DelivestWeb.Schemas.CartPreviewSchemas do
  alias OpenApiSpex.Schema

  defmodule PreviewRequest do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "CartPreviewRequest",
      type: :object,
      properties: %{
        branch_id: %Schema{type: :string, format: :uuid, nullable: true},
        fulfillment_type: %Schema{type: :string, enum: ["dine_in", "delivery", "pickup"]},
        address: %Schema{
          type: :object,
          nullable: true,
          properties: %{
            latitude: %Schema{type: :number, nullable: true},
            longitude: %Schema{type: :number, nullable: true},
            street: %Schema{type: :string, nullable: true},
            house: %Schema{type: :string, nullable: true},
            formatted: %Schema{type: :string, nullable: true}
          }
        },
        address_by_operator: %Schema{type: :boolean, default: false},
        spend_points: %Schema{type: :boolean, default: false}
      },
      required: [:fulfillment_type]
    })
  end

  defmodule PreviewData do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "CartPreviewData",
      type: :object,
      properties: %{
        status: %Schema{type: :string},
        branch_id: %Schema{type: :string, format: :uuid},
        cart_revision: %Schema{type: :string},
        catalog_version: %Schema{type: :integer, nullable: true},
        goods_total: %Schema{
          type: :integer,
          description: "Товары после скидок и списания баллов, копейки"
        },
        allowed_points: %Schema{
          type: :integer,
          description: "Максимальное списание баллов сверх товаров за звёзды"
        },
        applied_points: %Schema{
          type: :integer,
          description: "Применённое списание баллов сверх товаров за звёзды"
        },
        earned_base_stars: %Schema{type: :integer},
        points_earned: %Schema{type: :integer},
        delivery: %Schema{
          type: :object,
          properties: %{
            status: %Schema{type: :string},
            price: %Schema{type: :integer, nullable: true},
            min_order: %Schema{type: :integer, nullable: true},
            minutes: %Schema{type: :integer, nullable: true},
            zone_id: %Schema{type: :string, format: :uuid, nullable: true}
          },
          required: [:status, :price]
        },
        total: %Schema{
          type: :integer,
          nullable: true,
          description: "К подтверждению в confirmed_payment_total, копейки"
        }
      },
      required: [
        :status,
        :branch_id,
        :cart_revision,
        :goods_total,
        :allowed_points,
        :applied_points,
        :earned_base_stars,
        :points_earned,
        :delivery,
        :total
      ]
    })
  end

  defmodule PreviewResponse do
    require OpenApiSpex
    alias DelivestWeb.Schemas.CartPreviewSchemas.PreviewData

    OpenApiSpex.schema(%{
      title: "CartPreviewResponse",
      type: :object,
      properties: %{data: PreviewData},
      required: [:data]
    })
  end
end
