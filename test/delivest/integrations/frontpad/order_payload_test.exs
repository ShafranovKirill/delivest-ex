defmodule Delivest.Integrations.Frontpad.OrderPayloadTest do
  use Delivest.DataCase, async: true

  alias Delivest.Integrations.Frontpad.{OrderPayload, Settings, Warnings}
  alias Delivest.Oms.{Order, OrderItem}
  alias Delivest.Oms.Order.AppliedPromotion

  test "maps cook_by to Frontpad datetime using the required format" do
    order = %Order{
      cook_by: ~U[2026-10-15 12:30:00Z],
      items: [%OrderItem{product_id: "product-1", quantity: 2}]
    }

    settings = %Settings{api_key: "secret"}
    products_map = %{"product-1" => %{external_id: "frontpad-product-1"}}

    assert {:ok, view} = OrderPayload.build(order, settings, products_map)

    assert {"datetime", "2026-10-15 15:30:00"} in OrderPayload.to_form_params(view)
  end

  test "omits Frontpad datetime when cook_by is empty" do
    order = %Order{items: []}
    settings = %Settings{api_key: "secret"}

    assert {:ok, view} = OrderPayload.build(order, settings, %{})

    refute Enum.any?(OrderPayload.to_form_params(view), fn {key, _value} -> key == "datetime" end)
  end

  test "takes phone, name and persons from the order snapshot" do
    order = %Order{
      items: [],
      customer_phone: "+79991234567",
      customer_phone_ext: "123",
      customer_name: "Иван",
      persons: 3
    }

    settings = %Settings{api_key: "secret"}

    assert {:ok, view} = OrderPayload.build(order, settings, %{})

    params = OrderPayload.to_form_params(view)
    assert {"phone", "+79991234567"} in params
    assert {"name", "Иван"} in params
    assert {"person", "3"} in params
    assert {"descr", "Добавочный 123"} in params
  end

  test "sends explicit zero persons to Frontpad" do
    assert {:ok, view} =
             OrderPayload.build(
               %Order{items: [], persons: 0, comment: "Без лука"},
               %Settings{api_key: "secret"},
               %{}
             )

    assert {"person", "0"} in OrderPayload.to_form_params(view)
    assert {"descr", "Без лука"} in OrderPayload.to_form_params(view)
  end

  test "omits the order number but keeps the customer comment" do
    order = %Order{items: [], number: "A123", comment: "Без лука"}

    assert {:ok, view} = OrderPayload.build(order, %Settings{api_key: "secret"}, %{})
    assert {"descr", "Без лука"} in OrderPayload.to_form_params(view)
  end

  test "delivery goes as the delivery product line or into the description" do
    order = %Order{items: [], delivery_amount: 15_000, comment: "Без лука"}

    assert {:ok, view} =
             OrderPayload.build(order, %Settings{api_key: "secret", delivery_article: "900"}, %{})

    params = OrderPayload.to_form_params(view)
    assert {"product[0]", "900"} in params
    assert {"product_kol[0]", "1"} in params
    assert {"product_price[0]", "150"} in params
    assert {"descr", "Без лука"} in params

    assert {:ok, view} = OrderPayload.build(order, %Settings{api_key: "secret"}, %{})
    params = OrderPayload.to_form_params(view)
    refute Enum.any?(params, fn {key, _value} -> key == "product[0]" end)
    assert {"descr", "Доставка 150 ₽. Без лука"} in params
  end

  test "free delivery omits both the configured delivery article and the delivery note" do
    order = %Order{items: [], delivery_amount: 0, comment: "Без лука"}
    settings = %Settings{api_key: "secret", delivery_article: "900"}

    assert {:ok, view} = OrderPayload.build(order, settings, %{})
    params = OrderPayload.to_form_params(view)

    refute Enum.any?(params, fn {key, _value} -> String.starts_with?(key, "product[") end)
    refute Enum.any?(params, fn {key, _value} -> String.starts_with?(key, "product_price[") end)
    assert {"descr", "Без лука"} in params
    refute Enum.any?(params, fn {_key, value} -> String.contains?(value, "Доставка") end)
  end

  test "sends the Frontpad branch as affiliate" do
    settings = %Settings{api_key: "secret", affiliate: "7"}

    assert {:ok, view} = OrderPayload.build(%Order{items: []}, settings, %{})
    assert {"affiliate", "7"} in OrderPayload.to_form_params(view)
  end

  test "maps the unified address and puts courier notes into the description" do
    order = %Order{
      items: [],
      comment: "Без лука",
      address: %Delivest.Oms.Order.Address{
        street: "ул Ленина",
        house: "10 к 2",
        entrance: "п.3",
        floor: "12",
        apartment: "45",
        intercom: "45В",
        comment: "Вход со двора"
      }
    }

    assert {:ok, payload} = OrderPayload.build(order, %Settings{api_key: "secret"}, %{})
    params = OrderPayload.to_form_params(payload)

    assert {"street", "ул Ленина"} in params
    assert {"home", "10 к 2"} in params
    assert {"pod", "3"} in params
    assert {"et", "12"} in params
    assert {"apart", "45"} in params
    assert {"descr", "Домофон 45В. Вход со двора. Без лука"} in params
  end

  test "localizes courier notes in Russian even when the caller uses English" do
    order = %Order{
      items: [],
      number: "A123",
      customer_phone_ext: "123",
      address: %Delivest.Oms.Order.Address{intercom: "45В", comment: "Вход со двора"}
    }

    params =
      Gettext.with_locale(DelivestWeb.Gettext, "en", fn ->
        assert {:ok, payload} = OrderPayload.build(order, %Settings{api_key: "secret"}, %{})
        OrderPayload.to_form_params(payload)
      end)

    assert {"descr", "Добавочный 123. Домофон 45В. Вход со двора"} in params
  end

  describe "discounts" do
    setup do
      order = %Order{
        items: [
          %OrderItem{product_id: "p1", quantity: 2, price: 7950, base_price: 10_000},
          %OrderItem{product_id: "p2", quantity: 1, price: 5000, base_price: 5000},
          %OrderItem{product_id: "p3", quantity: 1, price: 0, base_price: 9000, gift: true}
        ]
      }

      products = %{
        "p1" => %{external_id: "a1"},
        "p2" => %{external_id: "a2"},
        "p3" => %{external_id: "a3"}
      }

      %{order: order, products: products}
    end

    test "forces discounted prices when price override is enabled", ctx do
      settings = %Settings{api_key: "secret", price_override: true}

      assert {:ok, view} = OrderPayload.build(ctx.order, settings, ctx.products)
      params = OrderPayload.to_form_params(view)

      assert {"product_price[0]", "79.5"} in params
      refute Enum.any?(params, fn {key, _} -> key == "product_price[1]" end)
      assert {"product_price[2]", "0"} in params
      refute Enum.any?(params, fn {key, _} -> key == "sale_amount" end)
    end

    test "manual rewards keep multiple free products and a discounted price", ctx do
      second = %OrderItem{product_id: "p4", price: 0, quantity: 2, base_price: 4000, gift: true}
      order = %{ctx.order | items: ctx.order.items ++ [second]}
      products = Map.put(ctx.products, "p4", %{external_id: "a4"})

      assert {:ok, view} =
               OrderPayload.build(
                 order,
                 %Settings{api_key: "secret", price_override: true},
                 products
               )

      params = OrderPayload.to_form_params(view)
      assert {"product_price[0]", "79.5"} in params
      assert {"product_price[2]", "0"} in params
      assert {"product_price[3]", "0"} in params
      refute Enum.any?(params, fn {key, _} -> key in ["certificate", "sale_amount"] end)
    end

    test "sends the whole discount as sale_amount otherwise", ctx do
      assert {:ok, view} =
               OrderPayload.build(ctx.order, %Settings{api_key: "secret"}, ctx.products)

      params = OrderPayload.to_form_params(view)

      assert {"sale_amount", "131"} in params
      refute Enum.any?(params, fn {key, _} -> String.starts_with?(key, "product_price") end)
    end
  end

  describe "CRM certificates" do
    defp order(certificate, mode, attrs \\ %{}) do
      promotion = %AppliedPromotion{
        promotion_id: Ecto.UUID.generate(),
        promo_code_id: Ecto.UUID.generate(),
        code: "SITE20",
        name: "Promo",
        discount: 2_000,
        crm_certificate: certificate,
        certificate_export_mode: mode
      }

      struct!(
        %Order{
          items: [
            %OrderItem{
              product_id: "p1",
              quantity: 1,
              base_price: 10_000,
              price: 8_000,
              modifiers: []
            }
          ],
          subtotal_amount: 10_000,
          discount_amount: 2_000,
          total_amount: 8_000,
          promotions: [promotion]
        },
        attrs
      )
    end

    defp form(
           order,
           settings \\ %Settings{api_key: "secret"},
           products \\ %{"p1" => %{external_id: "a1"}}
         ) do
      assert {:ok, payload} = OrderPayload.build(order, settings, products)
      {payload, OrderPayload.to_form_params(payload)}
    end

    test "sends matching amount once instead of the website discount" do
      cert = %{
        "provider" => "frontpad",
        "code" => "CERT20",
        "type" => "amount",
        "amount" => 2_000
      }

      {_payload, params} = form(order(cert, "cart_amount"))

      assert {"certificate", "CERT20"} in params
      refute Enum.any?(params, fn {key, _} -> key == "sale_amount" end)

      {_payload, params} =
        form(order(cert, "cart_amount"), %Settings{api_key: "secret", price_override: true})

      assert {"certificate", "CERT20"} in params
      assert {"product_price[0]", "100"} in params
      refute {"product_price[0]", "80"} in params
    end

    test "paid certificate article is added once by Frontpad, preserving delivery" do
      cert = %{
        "reward" => true,
        "provider" => "frontpad",
        "code" => "CERT20",
        "type" => "product",
        "product_id" => "a1",
        "price" => 8000
      }

      base = order(cert, "single_price")

      other = %OrderItem{
        product_id: "p2",
        quantity: 1,
        price: 3000,
        base_price: 3000,
        modifiers: []
      }

      checked = %{
        base
        | items: base.items ++ [other],
          total_amount: 12_000,
          delivery_amount: 1000
      }

      {payload, _} =
        form(checked, %Settings{api_key: "secret", delivery_article: "ship"}, %{
          "p1" => %{external_id: "a1"},
          "p2" => %{external_id: "a2"}
        })

      assert payload.certificate == "CERT20"
      assert Enum.map(payload.products, & &1.external_id) == ["a2", "ship"]
      assert is_nil(payload.sale_amount)
    end

    test "keeps website discount for percent, mismatch, points and a second promotion" do
      percent = %{"provider" => "frontpad", "code" => "CERT20", "type" => "percent", "sale" => 20}

      amount = %{
        "provider" => "frontpad",
        "code" => "CERT20",
        "type" => "amount",
        "amount" => 2_000
      }

      for checked <- [
            order(percent, nil),
            order(%{amount | "amount" => 1_000}, "cart_amount"),
            order(amount, "cart_amount", %{points_spent: 1}),
            order(amount, "cart_amount", %{
              promotions: [
                hd(order(amount, "cart_amount").promotions),
                %AppliedPromotion{name: "Other"}
              ]
            })
          ] do
        {payload, params} = form(checked)
        assert {"sale_amount", "20"} in params
        refute Enum.any?(params, fn {key, _} -> key == "certificate" end)
        assert payload.certificate_alert
        assert String.contains?(Warnings.apply(%{}, payload, checked).alert, "CERT20")
      end
    end

    test "sends a single free gift as certificate without duplicating its product" do
      cert = %{
        "provider" => "frontpad",
        "code" => "GIFT01",
        "type" => "product",
        "product_id" => "gift",
        "price" => 0
      }

      gift = %OrderItem{
        product_id: "p2",
        quantity: 1,
        base_price: 5_000,
        price: 0,
        gift: true,
        modifiers: []
      }

      checked =
        order(cert, "single_gift", %{
          items: [
            %OrderItem{
              product_id: "p1",
              quantity: 1,
              base_price: 10_000,
              price: 10_000,
              modifiers: []
            },
            gift
          ],
          discount_amount: 0,
          total_amount: 10_000
        })

      checked = %{checked | promotions: [%{hd(checked.promotions) | discount: 0}]}

      {_payload, params} =
        form(checked, %Settings{api_key: "secret"}, %{
          "p1" => %{external_id: "a1"},
          "p2" => %{external_id: "gift"}
        })

      assert {"certificate", "GIFT01"} in params
      assert {"product[0]", "a1"} in params
      refute Enum.any?(params, fn {key, _} -> key == "product[1]" end)
      refute Enum.any?(params, fn {key, _} -> key == "sale_amount" end)
    end

    test "keeps old behavior without a binding and falls back on malformed binding" do
      cert = %{"provider" => "frontpad", "code" => nil, "type" => "amount", "amount" => 2_000}
      {_payload, params} = form(order(cert, "cart_amount"))
      assert {"sale_amount", "20"} in params
      refute Enum.any?(params, fn {key, _} -> key == "certificate" end)

      {_payload, params} = form(%{order(cert, "cart_amount") | promotions: []})
      assert {"sale_amount", "20"} in params
      refute Enum.any?(params, fn {key, _} -> key == "certificate" end)
    end

    test "warns when Frontpad accepts an order but rejects its certificate" do
      cert = %{
        "provider" => "frontpad",
        "code" => "CERT20",
        "type" => "amount",
        "amount" => 2_000
      }

      checked = order(cert, "cart_amount")
      {payload, _params} = form(checked)

      delivery = Warnings.apply(%{warnings: %{"invalid_certificate" => true}}, payload, checked)
      assert String.contains?(delivery.alert, "CERT20")
      assert String.contains?(delivery.alert, "не применил")
    end
  end

  test "requires an api key" do
    assert {:error, :missing_api_key} = OrderPayload.build(%Order{items: []}, %Settings{}, %{})
  end

  describe "payment and order marks" do
    alias Delivest.Integrations.Frontpad.{PaymentCodes, StatusCodes, TagCodes}

    defp params(order, settings) do
      {:ok, payload} = OrderPayload.build(%{order | items: []}, settings, %{})
      OrderPayload.to_form_params(payload)
    end

    test "default payment codes are cash 1 and card 2, online falls back to card" do
      settings = %Settings{api_key: "secret"}

      assert {"pay", "1"} in params(%Order{payment_method: :cash}, settings)
      assert {"pay", "2"} in params(%Order{payment_method: :card_offline}, settings)
      assert {"pay", "2"} in params(%Order{payment_method: :online}, settings)
    end

    test "configured payment codes are sent" do
      settings = %Settings{
        api_key: "secret",
        payments: %PaymentCodes{cash: "1", card_offline: "", online: "317"}
      }

      assert {"pay", "317"} in params(%Order{payment_method: :online}, settings)
      assert {"pay", "2"} in params(%Order{payment_method: :card_offline}, settings)
    end

    test "the source and online payment become order marks" do
      settings = %Settings{
        api_key: "secret",
        tags: %TagCodes{app: "1500", yandex_eda: "1363", paid_online: "1291"}
      }

      params = params(%Order{source: "yandex_eda", payment_method: :online}, settings)
      assert {"tags[0]", "1363"} in params
      assert {"tags[1]", "1291"} in params

      params = params(%Order{source: "staff", payment_method: :cash}, settings)
      refute Enum.any?(params, fn {key, _value} -> String.starts_with?(key, "tags") end)
    end

    test "no more than five status hooks, the least needed is dropped" do
      codes = %StatusCodes{
        accepted: "1",
        preparing: "2",
        ready: "3",
        delivering: "4",
        completed: "5",
        cancelled: "6"
      }

      assert Enum.sort(StatusCodes.codes(codes)) == ["2", "3", "4", "5", "6"]
    end

    test "codes are digits only" do
      refute PaymentCodes.changeset(%PaymentCodes{}, %{"online" => "abc"}).valid?
      refute TagCodes.changeset(%TagCodes{}, %{"app" => "1 2"}).valid?
      assert TagCodes.changeset(%TagCodes{}, %{"app" => "1500", "staff" => ""}).valid?
    end
  end

  test "a modifier with an article goes as a product tied to its parent" do
    order = %Order{
      items: [
        %OrderItem{
          product_id: "pizza",
          quantity: 2,
          modifiers: [
            %Delivest.Oms.OrderItemModifier{
              modifier_id: "cheese",
              name: "Сыр",
              price: 5_000,
              quantity: 1
            },
            %Delivest.Oms.OrderItemModifier{
              modifier_id: "thin",
              name: "Тонкое",
              price: 0,
              quantity: 1
            }
          ]
        }
      ]
    }

    products = %{"pizza" => %{external_id: "10"}, "cheese" => %{external_id: "77"}}
    assert {:ok, view} = OrderPayload.build(order, %Settings{api_key: "secret"}, products)
    params = OrderPayload.to_form_params(view)

    assert {"product[0]", "10"} in params
    assert {"product[1]", "77"} in params
    assert {"product_kol[1]", "2"} in params
    assert {"product_mod[1]", "0"} in params

    paid_without_article =
      put_in(order.items, [
        %{
          hd(order.items)
          | modifiers: [
              %Delivest.Oms.OrderItemModifier{
                modifier_id: "bacon",
                name: "Бекон",
                price: 7_000,
                quantity: 1
              }
            ]
        }
      ])

    assert {:error, {:missing_external_id, "bacon"}} =
             OrderPayload.build(paid_without_article, %Settings{api_key: "secret"}, products)
  end
end
