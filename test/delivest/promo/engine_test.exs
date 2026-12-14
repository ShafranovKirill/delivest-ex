defmodule Delivest.Promo.EngineTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Promo

  setup do
    branch = insert(:branch)
    pizza = insert_branch_product(branch.id, slug: "pizza", name: "Pizza", price: 50_000)
    cola = insert_branch_product(branch.id, slug: "cola", name: "Cola", price: 9000)
    %{branch: branch, pizza: pizza, cola: cola}
  end

  defp item(product, quantity),
    do: %{
      product_id: product.id,
      name: product.name,
      image_url: nil,
      price: product.price,
      quantity: quantity
    }

  defp price(branch, items, context \\ %{}),
    do: Promo.price(items, Map.put(context, :branch_id, branch.id))

  test "returns plain totals without promotions", %{branch: branch, pizza: pizza} do
    result = price(branch, [item(pizza, 2)])

    assert %{subtotal: 100_000, discount: 0, total: 100_000, applied: [], hints: [], code: nil} =
             result
  end

  test "first-order promotion offers sign-in to guests", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: "when first_order then discount 10%")
    client = insert(:client)

    assert %{total: 50_000, hints: [%{reasons: [%{type: :requires_client}]}]} =
             price(branch, [item(pizza, 1)], %{client_id: client.id})

    assert %{total: 45_000, applied: [_]} =
             price(branch, [item(pizza, 1)], %{
               client_id: client.id,
               authenticated_client_id: client.id
             })
  end

  test "two legacy combinable first-order automatics grant only one reward", %{
    branch: branch,
    pizza: pizza
  } do
    first =
      insert_promotion(branch.id,
        combinable: true,
        priority: 20,
        rules: "when first_order then discount 10%"
      )

    insert_promotion(branch.id,
      combinable: true,
      priority: 10,
      rules: "when first_order then discount 20%"
    )

    client = insert(:client)

    assert %{total: 45_000, applied: [%{promotion_id: id}]} =
             price(branch, [item(pizza, 1)], %{
               client_id: client.id,
               authenticated_client_id: client.id
             })

    assert id == first.id
  end

  test "entered first-order code wins over a combinable automatic", %{
    branch: branch,
    pizza: pizza
  } do
    code_promotion =
      insert_promotion(branch.id,
        kind: :public_code,
        combinable: true,
        rules: "when first_order then discount 10%"
      )

    insert_code(code_promotion, code: "FIRSTCODE")

    insert_promotion(branch.id,
      combinable: true,
      priority: 100,
      rules: "when first_order then discount 20%"
    )

    client = insert(:client)

    assert %{total: 45_000, applied: [%{promotion_id: id}]} =
             price(branch, [item(pizza, 1)], %{
               client_id: client.id,
               authenticated_client_id: client.id,
               code: "FIRSTCODE"
             })

    assert id == code_promotion.id
  end

  test "first-order priority 100 wins over older ordinary discounts", %{
    branch: branch,
    pizza: pizza
  } do
    for combinable <- [false, true] do
      ordinary =
        insert_promotion(branch.id,
          combinable: combinable,
          priority: 0,
          rules: "then discount 5%"
        )

      first =
        insert_promotion(branch.id,
          priority: 100,
          combinable: false,
          rules: "when first_order then discount 10%"
        )

      client = insert(:client)

      assert %{total: 45_000, applied: [%{promotion_id: id}]} =
               price(branch, [item(pizza, 1)], %{
                 client_id: client.id,
                 authenticated_client_id: client.id
               })

      assert id == first.id

      Repo.delete!(first)
      Repo.delete!(ordinary)
      Delivest.Promo.Catalog.invalidate(branch.id)
    end
  end

  test "applies a percent discount with a cap", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: "then discount 20% max 150")

    assert %{subtotal: 100_000, discount: 15_000, total: 85_000, applied: [%{discount: 15_000}]} =
             price(branch, [item(pizza, 2)])
  end

  test "rounds product unit prices and the cart discount in kopecks", %{
    branch: branch,
    pizza: pizza,
    cola: cola
  } do
    insert_promotion(branch.id, rules: ~s(then discount 1% on "pizza", discount 1%))

    assert %{
             subtotal: 152,
             discount: 4,
             total: 148,
             lines: [%{quantity: 2, total: 97}, %{quantity: 1, total: 51}]
           } = price(branch, [item(%{pizza | price: 50}, 2), item(%{cola | price: 52}, 1)])
  end

  test "caps combined product and cart discounts at a ruble left", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: ~s(then discount 1 rub on "pizza", discount 1 rub))

    for remainder <- [0, 1, 99, 100, 101] do
      subtotal = 200 + remainder
      result = price(branch, [item(%{pizza | price: subtotal}, 1)])
      assert result.total == max(remainder, 100)
      assert result.discount == subtotal - result.total
      assert [%{discount: discount}] = result.applied
      assert discount == result.discount
      assert Enum.sum_by(result.lines, & &1.total) == result.total
    end
  end

  test "100 percent product discounts preserve cheap prices and reserve only once per basket",
       %{branch: branch, pizza: pizza, cola: cola} do
    insert_promotion(branch.id, rules: ~s(then discount 100% on "pizza", discount 100% on "cola"))

    for price <- [0, 1, 99, 100] do
      assert %{total: ^price, discount: 0, applied: []} =
               price(branch, [item(%{pizza | price: price}, 1)])
    end

    result = price(branch, [item(pizza, 2), item(cola, 1)])
    assert result.total == 100
    assert result.discount == 108_900
    assert Enum.sum_by(result.lines, & &1.total) == 100
    assert [%{discount: 108_900}] = result.applied
  end

  test "spreads a fixed discount across lines", %{branch: branch, pizza: pizza, cola: cola} do
    insert_promotion(branch.id, rules: "then discount 100 rub")

    result = price(branch, [item(pizza, 1), item(cola, 1)])

    assert result.total == 49_000
    assert result.lines |> Enum.map(& &1.total) |> Enum.sum() == 49_000
  end

  test "adds a gift line once the subtotal is reached", %{branch: branch, pizza: pizza} do
    promotion =
      insert_promotion(branch.id,
        name: "Free cola",
        rules: ~s(when subtotal >= 1000 then gift "cola")
      )

    assert %{hints: [%{name: "Free cola", reasons: [%{type: :subtotal, missing: 50_000}]}]} =
             price(branch, [item(pizza, 1)])

    result = price(branch, [item(pizza, 2)])

    assert [%{gift: false}, %{gift: true, total: 0, quantity: 1, name: "Cola"}] = result.lines
    assert [%{promotion_id: id, gifts: [%{name: "Cola", quantity: 1}]}] = result.applied
    assert id == promotion.id
    assert result.total == 100_000
  end

  test "requires selected products", %{branch: branch, pizza: pizza, cola: cola} do
    insert_promotion(branch.id, rules: ~s(when has "pizza" x2 then discount 10%))

    assert %{hints: [%{reasons: [%{type: :product, missing: 1}]}], total: 59_000} =
             price(branch, [item(pizza, 1), item(cola, 1)])

    assert %{total: 90_000} = price(branch, [item(pizza, 2)])
  end

  test "waits for the fulfillment type", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: "when fulfillment in (pickup) then discount 10%")

    assert %{total: 50_000, hints: [%{reasons: [%{type: :fulfillment, allowed: [:pickup]}]}]} =
             price(branch, [item(pizza, 1)])

    assert %{total: 45_000} = price(branch, [item(pizza, 1)], %{fulfillment_type: "pickup"})

    assert %{total: 50_000, hints: [_]} =
             price(branch, [item(pizza, 1)], %{fulfillment_type: "delivery"})
  end

  test "respects time windows in local time", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: "when time 11:00..16:00 then discount 10%")

    noon = DateTime.new!(~D[2026-10-20], ~T[12:00:00], Delivest.LocalTime.timezone())
    night = DateTime.new!(~D[2026-10-20], ~T[23:00:00], Delivest.LocalTime.timezone())

    assert %{total: 45_000} = price(branch, [item(pizza, 1)], %{now: utc(noon)})

    assert %{total: 50_000, hints: [%{reasons: [%{type: :time}]}]} =
             price(branch, [item(pizza, 1)], %{now: utc(night)})
  end

  test "prices products with the best sale", %{branch: branch, pizza: pizza, cola: cola} do
    insert_promotion(branch.id, combinable: true, rules: ~s(then price "pizza" 450))
    insert_promotion(branch.id, combinable: true, rules: ~s(then discount 20% on "pizza"))

    result = price(branch, [item(pizza, 2), item(cola, 1)])

    assert result.total == 40_000 * 2 + 9000
    assert [%{discount: 20_000}] = result.applied
  end

  test "a fixed price leaves the modifiers on top", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: ~s(then price "pizza" 300))

    line =
      pizza
      |> item(2)
      |> Map.merge(%{price: 50_000 + 15_000, modifiers: [%{price: 7500, quantity: 2}]})

    assert %{total: 90_000, discount: 40_000} = price(branch, [line])
  end

  test "does not combine non-combinable promotions", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, priority: 10, rules: "then discount 10%")
    insert_promotion(branch.id, priority: 1, combinable: true, rules: "then discount 50 rub")

    assert %{total: 45_000, applied: [_]} = price(branch, [item(pizza, 1)])
  end

  test "combines combinable promotions percent first", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, combinable: true, rules: "then discount 50 rub")
    insert_promotion(branch.id, combinable: true, rules: "then discount 10%")

    assert %{total: 40_000, applied: [_, _]} = price(branch, [item(pizza, 1)])
  end

  test "an entered code beats automatic promotions", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, priority: 100, rules: "then discount 10%")
    code_promo = insert_promotion(branch.id, kind: :public_code, rules: "then discount 30%")
    insert_code(code_promo, code: "SUMMER")

    result = price(branch, [item(pizza, 1)], %{code: " summer "})

    assert %{total: 35_000, code: %{status: :applied, code: "SUMMER"}} = result
    assert [%{promotion_id: id, code: "SUMMER"}] = result.applied
    assert id == code_promo.id
  end

  test "keeps a code pending until its conditions are met", %{branch: branch, pizza: pizza} do
    promo =
      insert_promotion(branch.id,
        kind: :public_code,
        rules: "when subtotal >= 1000 then discount 100 rub"
      )

    insert_code(promo, code: "BIG")

    assert %{
             total: 50_000,
             code: %{status: :pending, reasons: [%{type: :subtotal, missing: 50_000}]}
           } =
             price(branch, [item(pizza, 1)], %{code: "BIG"})

    assert %{total: 90_000, code: %{status: :applied}} =
             price(branch, [item(pizza, 2)], %{code: "BIG"})
  end

  test "rejects unknown, disabled, expired and future codes", %{branch: branch, pizza: pizza} do
    assert %{code: %{status: :rejected, reason: :not_found}} =
             price(branch, [item(pizza, 1)], %{code: "NOPE"})

    disabled = insert_promotion(branch.id, kind: :public_code, enabled: false)
    insert_code(disabled, code: "OFF")
    assert %{code: %{reason: :inactive}} = price(branch, [item(pizza, 1)], %{code: "OFF"})

    expired =
      insert_promotion(branch.id,
        kind: :public_code,
        ends_at: DateTime.add(DateTime.utc_now(:second), -60)
      )

    insert_code(expired, code: "OLD")

    assert %{code: %{reason: :expired}, total: 50_000} =
             price(branch, [item(pizza, 1)], %{code: "OLD"})

    future =
      insert_promotion(branch.id,
        kind: :public_code,
        starts_at: DateTime.add(DateTime.utc_now(:second), 3600)
      )

    insert_code(future, code: "SOON")
    assert %{code: %{reason: :not_started}} = price(branch, [item(pizza, 1)], %{code: "SOON"})
  end

  test "binds personal codes to their owner", %{branch: branch, pizza: pizza} do
    owner = insert(:client)
    stranger = insert(:client)
    promo = insert_promotion(branch.id, kind: :personal_code, rules: "then discount 100 rub")
    insert_code(promo, code: "MINE", client_id: owner.id)

    assert %{code: %{reason: :requires_client}} = price(branch, [item(pizza, 1)], %{code: "MINE"})

    assert %{code: %{reason: :not_owner}} =
             price(branch, [item(pizza, 1)], %{code: "MINE", client_id: stranger.id})

    assert %{total: 40_000, code: %{status: :applied}} =
             price(branch, [item(pizza, 1)], %{code: "MINE", client_id: owner.id})
  end

  test "asks to sign in for per-client automatic promotions", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, per_client_limit: 1, rules: "then discount 100 rub")

    assert %{total: 50_000, hints: [%{reasons: [%{type: :requires_client}]}]} =
             price(branch, [item(pizza, 1)])

    assert %{total: 40_000} = price(branch, [item(pizza, 1)], %{client_id: insert(:client).id})
  end

  test "skips effects referencing missing products", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: ~s(then gift "ghost"))

    assert %{lines: [%{gift: false}], total: 50_000} = price(branch, [item(pizza, 1)])
  end

  test "overlays unconditional sales on the menu", %{branch: branch, pizza: pizza, cola: cola} do
    insert_promotion(branch.id, rules: ~s(then price "pizza" 399))
    insert_promotion(branch.id, rules: ~s(when subtotal >= 10 then price "cola" 1))

    menu = [
      %{
        id: "c",
        name: "C",
        products: [%{id: pizza.id, price: 50_000}, %{id: cola.id, price: 9000}]
      }
    ]

    assert [%{products: [%{price: 39_900, old_price: 50_000}, %{price: 9000, old_price: nil}]}] =
             Promo.overlay_menu(menu, branch.id)
  end

  test "code-based product discounts do not change the public menu price", %{
    branch: branch,
    pizza: pizza
  } do
    menu = [%{id: "c", products: [%{id: pizza.id, price: pizza.price}]}]

    insert_promotion(branch.id, kind: :public_code, rules: ~s(then price "pizza" 399))
    insert_promotion(branch.id, kind: :personal_code, rules: ~s(then discount 20% on "pizza"))

    assert [%{products: [%{price: 50_000, old_price: nil}]}] = Promo.overlay_menu(menu, branch.id)

    insert_promotion(branch.id, kind: :automatic, rules: ~s(then price "pizza" 399))

    assert [%{products: [%{price: 39_900, old_price: 50_000}]}] =
             Promo.overlay_menu(menu, branch.id)
  end

  test "does not report promotions without an effect on the cart", %{branch: branch, cola: cola} do
    insert_promotion(branch.id, rules: ~s(then price "pizza" 299))

    assert %{applied: [], total: 9000} = price(branch, [item(cola, 1)])
  end

  test "lines always add up to the total on random carts", %{branch: branch} do
    products =
      for index <- 1..5,
          do: insert_branch_product(branch.id, slug: "p#{index}", price: Enum.random(1..99_999))

    insert_promotion(branch.id, combinable: true, rules: "then discount 7% max 333.33")
    insert_promotion(branch.id, combinable: true, rules: "then discount 99.99 rub")
    insert_promotion(branch.id, combinable: true, rules: ~s[then discount 13% on ("p1", "p2")])

    for _round <- 1..50 do
      items =
        products
        |> Enum.take_random(Enum.random(1..5))
        |> Enum.map(&item(&1, Enum.random(1..7)))

      result = price(branch, items)
      paid = Enum.reject(result.lines, & &1.gift)

      assert paid |> Enum.map(& &1.total) |> Enum.sum() == result.total
      assert result.subtotal - result.discount == result.total
      assert result.applied |> Enum.map(& &1.discount) |> Enum.sum() == result.discount

      for line <- paid do
        units = Delivest.Money.split_unit_price(line.total, line.quantity)
        assert units |> Enum.map(fn {unit, count} -> unit * count end) |> Enum.sum() == line.total
      end
    end
  end

  defp utc(datetime), do: DateTime.shift_zone!(datetime, "Etc/UTC")

  test "list quantities sum paid products and choice is once per order", %{
    branch: branch,
    pizza: pizza,
    cola: cola
  } do
    promotion =
      insert_promotion(branch.id,
        rules: ~s|when has ("pizza", "cola") x3 then gift ("pizza", "cola") x1|
      )

    assert [%{reasons: [%{type: :products, missing: 1, names: ["Pizza", "Cola"]}]}] =
             price(branch, [item(pizza, 2)]).hints

    result = price(branch, [item(pizza, 2), item(cola, 1)])

    assert [%{gift_choice: %{required: 1, available: true, selected: []}, gifts: []}] =
             result.applied

    for quantity <- [3, 6, 9] do
      result =
        price(branch, [item(pizza, quantity)], %{promo_gifts: %{promotion.id => [cola.id]}})

      assert [%{product_id: id, quantity: 1, total: 0, modifiers: []}] =
               Enum.filter(result.lines, & &1.gift)

      assert id == cola.id
    end
  end

  test "full distinct set is required and current availability overrides warm catalog", %{
    branch: branch,
    pizza: pizza,
    cola: cola
  } do
    promotion = insert_promotion(branch.id, rules: ~s|then gift ("pizza", "cola") x2|)

    assert price(branch, [item(pizza, 1)], %{promo_gifts: %{promotion.id => [pizza.id]}}).applied
           |> hd()
           |> Map.get(:gifts) == []

    result =
      price(branch, [item(pizza, 1)], %{
        promo_gifts: %{promotion.id => [Ecto.UUID.generate(), pizza.id, pizza.id, cola.id]}
      })

    assert length(Enum.filter(result.lines, & &1.gift)) == 2
    Delivest.Net.Stops.replace_external(branch.id, "test", [cola.id])

    result =
      price(branch, [item(pizza, 1)], %{promo_gifts: %{promotion.id => [pizza.id, cola.id]}})

    assert [%{gifts: [], gift_choice: %{available: false, selected: [id], options: [_]}}] =
             result.applied

    assert id == pizza.id
  end

  test "missing list member does not disable the condition", %{branch: branch, pizza: pizza} do
    insert_promotion(branch.id, rules: ~s|when has ("missing", "pizza") x3 then discount 10%|)
    assert price(branch, [item(pizza, 3)]).discount == 15_000
  end
end
