defmodule DelivestWeb.Schemas.BranchSchemas do
  alias OpenApiSpex.Schema

  defmodule BranchInfoResponse do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "BranchInfoResponse",
      type: :object,
      properties: %{
        id: %Schema{type: :string, format: :uuid, example: "8f3b2c10-91ab-4cd2-81e2-123456789abc"},
        address: %Schema{type: :string, example: "ул. Пушкина, д. 10", nullable: true},
        city: %Schema{
          type: :string,
          example: "Тюмень",
          nullable: true,
          description: "Город доставки, в нём ищутся адреса"
        },
        timezone: %Schema{
          type: :string,
          example: "Asia/Yekaterinburg",
          description:
            "Часовой пояс филиала: по нему считаются часы работы, «сегодня» и время доставки"
        },
        latitude: %Schema{type: :number, format: :float, example: 55.7558, nullable: true},
        longitude: %Schema{type: :number, format: :float, example: 37.6173, nullable: true},
        phone_number: %Schema{type: :string, example: "+79990000000", nullable: true},
        delivery_time: %Schema{
          type: :integer,
          example: "30",
          description:
            "Общий срок доставки до выбора адреса: фиксированное время или базовый расчёт"
        },
        preorder_enabled: %Schema{type: :boolean},
        preorder_when_closed: %Schema{type: :boolean},
        preorder_days: %Schema{type: :integer, minimum: 0, maximum: 30},
        timing_mode: %Schema{type: :string, enum: ["fixed", "calculated"]},
        fixed_delivery_minutes: %Schema{type: :integer},
        kitchen_minutes: %Schema{type: :integer},
        packing_minutes: %Schema{type: :integer},
        travel_minutes: %Schema{type: :integer},
        manual_rating: %Schema{type: :number, format: :float, nullable: true},
        notifications_enabled: %Schema{
          type: :boolean,
          description: "Customer notification capability for this branch"
        },
        stocks_enabled: %Schema{type: :boolean},
        promotions_enabled: %Schema{type: :boolean},
        couriers_enabled: %Schema{type: :boolean},
        yandex_delivery_enabled: %Schema{type: :boolean},
        analytics_funnel_enabled: %Schema{
          type: :boolean,
          description: "Funnel event capture is enabled for this branch"
        },
        analytics_links_enabled: %Schema{
          type: :boolean,
          description: "Trusted advertising link tracking is enabled for this branch"
        },
        intake: %Schema{
          type: :object,
          description:
            "Режим приёма: normal, load (добавка к времени) или paused (заказы закрыты)",
          properties: %{
            mode: %Schema{type: :string, enum: ["normal", "load", "paused"]},
            extra_minutes: %Schema{type: :integer},
            until: %Schema{type: :string, format: :"date-time", nullable: true},
            reason: %Schema{type: :string, nullable: true}
          }
        },
        maintenance: %Schema{
          type: :object,
          description: "Эффективный режим технических работ витрины",
          properties: %{
            enabled: %Schema{type: :boolean},
            reason: %Schema{type: :string, nullable: true, enum: ["franchise", "branch"]}
          },
          required: [:enabled, :reason]
        },
        loyalty: %Schema{
          type: :object,
          description: "Бонусная система филиала: за каждые per_rubles ₽ начисляется stars звёзд",
          properties: %{
            enabled: %Schema{type: :boolean},
            per_rubles: %Schema{type: :integer, nullable: true},
            stars: %Schema{type: :integer, nullable: true},
            expire_days: %Schema{type: :integer, nullable: true},
            spend_enabled: %Schema{
              type: :boolean,
              description: "Можно списывать звёзды с суммы заказа"
            },
            max_percent: %Schema{
              type: :integer,
              nullable: true,
              description: "Максимальная доля заказа в процентах, которую можно оплатить звёздами"
            }
          }
        },
        fulfillment_methods: %Schema{
          type: :array,
          items: %Schema{type: :string, enum: ["delivery", "pickup", "dine_in"]},
          description: "Включённые способы получения заказа"
        },
        payment_methods: %Schema{
          type: :array,
          items: %Schema{type: :string, enum: ["cash", "card_offline", "online"]},
          description: "Способы оплаты, включённые на филиале"
        },
        delivery: %Schema{
          type: :object,
          properties: %{
            map_address: %Schema{
              type: :boolean,
              description: "Включён ли выбор адреса по карте на сайте"
            },
            address_mode_set: %Schema{
              type: :boolean,
              description: "Способ выбора адреса явно настроен для филиала"
            },
            show_city: %Schema{
              type: :boolean,
              description: "Показывать поле города при ручном вводе адреса"
            },
            operator_address: %Schema{
              type: :boolean,
              description: "Разрешена ли галочка «назову адрес оператору» в форме заказа"
            }
          },
          additionalProperties: true
        },
        special_hours: %Schema{
          type: :object,
          additionalProperties: true,
          description: "Исключения по датам (ISO-дата → enabled, open, close) поверх недели",
          example: %{"2026-12-31" => %{enabled: true, open: "10:00", close: "18:00"}}
        },
        working_hours: %Schema{
          type: :object,
          additionalProperties: true,
          example: %{
            monday: %{enabled: true, open: "09:00", close: "22:00"},
            sunday: %{enabled: false, open: nil, close: nil}
          },
          nullable: true
        },
        vk_url: %Schema{type: :string, example: "https://vk.com/group_name", nullable: true},
        whatsapp_url: %Schema{type: :string, example: "https://wa.me/79990000000", nullable: true},
        instagram_url: %Schema{
          type: :string,
          example: "https://instagram.com/profile_name",
          nullable: true
        },
        ycart_settings: %Schema{
          type: :object,
          properties: %{
            enabled: %Schema{type: :boolean, example: true, nullable: true},
            yandex_org_id: %Schema{type: :string, example: "123456789", nullable: true}
          },
          additionalProperties: true,
          nullable: true
        },
        vk_ads: %Schema{
          type: :object,
          properties: %{
            enabled: %Schema{type: :boolean},
            counter_id: %Schema{type: :string, nullable: true}
          }
        }
      },
      required: [:id]
    })
  end

  defmodule Branch do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Branch",
      type: :object,
      properties: %{
        id: %Schema{type: :string, format: :uuid, example: "c4a3b8e0-1234-5678-9abc-def012345678"},
        name: %Schema{type: :string, example: "Центральный филиал"},
        slug: %Schema{type: :string, example: "central"},
        is_active: %Schema{type: :boolean, example: true},
        branch_info: %Schema{anyOf: [BranchInfoResponse, %Schema{type: :null}]}
      },
      required: [:id, :name, :slug, :is_active]
    })
  end

  defmodule BranchResponse do
    require OpenApiSpex
    alias DelivestWeb.Schemas.BranchSchemas.Branch

    OpenApiSpex.schema(%{
      title: "BranchResponse",
      type: :object,
      properties: %{
        data: Branch
      },
      required: [:data]
    })
  end

  defmodule BranchListResponse do
    require OpenApiSpex
    alias DelivestWeb.Schemas.BranchSchemas.Branch

    OpenApiSpex.schema(%{
      title: "BranchListResponse",
      type: :object,
      properties: %{
        data: %Schema{type: :array, items: Branch}
      },
      required: [:data]
    })
  end
end
