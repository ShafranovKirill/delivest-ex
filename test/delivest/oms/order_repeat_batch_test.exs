defmodule Delivest.Oms.OrderRepeatBatchTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Net.{Modifier, ModifierGroup, Modifiers, ProductModifierGroup, Stops}

  alias Delivest.Oms.{
    Cart,
    CartItem,
    CartLines,
    Carts,
    Order,
    OrderItem,
    OrderItemModifier,
    OrderRepeat
  }

  alias Delivest.Relations

  test "repeat rejects a cart bound to another client before loading order lines" do
    owner = insert(:client)
    other = insert(:client)
    branch = insert(:branch, is_active: true)

    target =
      Repo.insert!(%Cart{
        branch_id: branch.id,
        session_id: Ecto.UUID.generate(),
        client_id: other.id
      })

    order =
      Repo.insert!(%Order{
        number: "B-#{System.unique_integer([:positive])}",
        daily_number: 1,
        business_date: Date.utc_today(),
        branch_id: branch.id,
        cart_id: cart(branch.id).id,
        client_id: owner.id
      })

    assert {:error, :cart_not_found} =
             Carts.repeat_order_for_session(target.id, target.session_id, owner.id, order.id)

    assert rows(target) == []
  end

  test "session repeat reads the catalog in constant queries and writes once per combo" do
    counts =
      for size <- [1, 10, 50] do
        branch = insert(:branch, is_active: true)
        category = category_for([branch])
        client = insert(:client)
        historical = cart(branch.id)
        target = cart(branch.id)

        order =
          Repo.insert!(%Order{
            number: "B-#{System.unique_integer([:positive])}",
            daily_number: 1,
            business_date: Date.utc_today(),
            branch_id: branch.id,
            cart_id: historical.id,
            client_id: client.id
          })

        for _ <- 1..size do
          component = insert_branch_product(branch.id, category: category)
          combo = insert_branch_product(branch.id, category: category, is_combo: true, price: 100)
          option = option(combo, component.id)

          item =
            Repo.insert!(%OrderItem{
              order_id: order.id,
              product_id: combo.id,
              title: combo.name,
              price: 100
            })

          Repo.insert!(%OrderItemModifier{
            order_item_id: item.id,
            modifier_id: option.id,
            group_name: "Main",
            name: option.name
          })
        end

        assert {:error, :cart_not_found} =
                 Carts.repeat_order_for_session(target.id, "foreign", client.id, order.id)

        assert rows(target) == []
        Cachex.del(:stop_cache, branch.id)

        queries =
          capture_queries(fn ->
            assert {:ok, view} =
                     Carts.repeat_order_for_session(
                       target.id,
                       target.session_id,
                       client.id,
                       order.id
                     )

            assert view.total_quantity == size
            assert view.subtotal_amount == size * 100
          end)

        all_selects = Enum.count(queries, &Regex.match?(~r/^\s*SELECT\b/i, &1))

        selects =
          Enum.count(
            queries,
            &Regex.match?(
              ~r/^SELECT .*"(products|modifiers|modifier_groups|product_modifier_groups|modifier_stops|product_stops|categories)"/is,
              &1
            )
          )

        writes =
          Enum.count(
            queries,
            &Regex.match?(~r/^(INSERT INTO|UPDATE|DELETE FROM) "cart_items"/i, &1)
          )

        IO.puts(
          "Relix repeat rows=#{size} catalog_selects=#{selects} all_selects=#{all_selects} cart_item_writes=#{writes}"
        )

        assert writes == size
        assert all_selects >= selects and selects > 0
        selects
      end

    assert length(Enum.uniq(counts)) == 1
  end

  test "component, product and modifier stops only exclude the affected branch" do
    first = insert(:branch, is_active: true)
    second = insert(:branch, is_active: true)
    category = category_for([first, second])
    component = insert_branch_product(first.id, category: category)
    combo = insert_branch_product(first.id, category: category, is_combo: true)
    plain = insert_branch_product(first.id, category: category)
    extra = insert_branch_product(first.id, category: category)
    choice = option(combo, component.id)
    topping = option(extra, nil)

    for p <- [component, combo, plain, extra] do
      {:ok, _} = Relations.attach(Repo, second.id, :product, p.id)
    end

    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    assert {:ok, _} = Stops.stop(staff, first.id, component, :until_resumed)
    assert {:ok, _} = Stops.stop(staff, first.id, plain, :until_resumed)
    assert {:ok, _} = Modifiers.stop(staff, first.id, topping, :until_resumed)

    lines = [
      {combo.id, 1, [choice.id]},
      {combo.id, 1},
      {plain.id, 1},
      {extra.id, 1, [topping.id]}
    ]

    denied = cart(first.id)
    allowed = cart(second.id)
    CartLines.append_lines(denied, lines)
    CartLines.append_lines(allowed, lines)
    assert rows(denied) == []
    assert Enum.sort(rows(allowed)) == Enum.sort([{combo.id, 1}, {plain.id, 1}, {extra.id, 1}])
  end

  test "branchless repeat merges identical choices and skips gifts, deleted links and unavailable rows" do
    target = cart(nil)
    product = insert(:product)
    inactive = insert(:product, is_active: false)
    a = option(product, nil)
    b = Repo.insert!(%Modifier{group_id: a.group_id, name: "B"})

    item = %OrderItem{
      product_id: product.id,
      quantity: 2,
      modifiers: [%OrderItemModifier{modifier_id: a.id}]
    }

    order = %Order{
      items: [
        item,
        item,
        %{item | gift: true},
        %{item | product_id: nil},
        %{item | modifiers: [%OrderItemModifier{modifier_id: b.id}]},
        %{item | modifiers: [%OrderItemModifier{modifier_id: Ecto.UUID.generate()}]}
      ]
    }

    CartLines.append_lines(
      target,
      OrderRepeat.lines(order) ++ [{inactive.id, 1}, {"invalid", 1}, {product.id, 1, :as_sold}]
    )

    assert Map.new(items(target), &{&1.modifier_key, &1.quantity}) == %{
             "#{a.id}*1" => 4,
             "#{b.id}*1" => 2,
             "" => 1
           }
  end

  test "quantity conflicts do not discard other lines or bypass the limit" do
    target = cart(nil)
    product = insert(:product)
    other = insert(:product)
    CartLines.append_lines(target, [{product.id, CartItem.max_quantity()}])
    CartLines.append_lines(target, [{product.id, 1}, {other.id, 2}])

    assert Enum.sort(rows(target)) ==
             Enum.sort([{product.id, CartItem.max_quantity()}, {other.id, 2}])
  end

  test "repeat reports skipped products from the catalog used for insertion" do
    target = cart(nil)
    available = insert(:product)
    unavailable = insert(:product, is_active: false)

    report =
      CartLines.append_lines_with_report(target, [
        {available.id, 2},
        {unavailable.id, 1}
      ])

    assert report.added_quantity == 2
    assert report.skipped == [%{product_id: unavailable.id, reason: :product_unavailable}]
    assert rows(target) == [{available.id, 2}]
  end

  defp category_for(branches) do
    category = insert(:category)

    for branch <- branches do
      {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    end

    category
  end

  defp option(product, component_id) do
    group = Repo.insert!(%ModifierGroup{name: "Main", min: 1, max: 1})
    Repo.insert!(%ProductModifierGroup{product_id: product.id, group_id: group.id, position: 0})

    Repo.insert!(%Modifier{
      group_id: group.id,
      name: "A",
      component_product_id: component_id,
      max_quantity: 1
    })
  end

  defp cart(branch_id),
    do: Repo.insert!(%Cart{branch_id: branch_id, session_id: Ecto.UUID.generate()})

  defp items(cart), do: Repo.all(from i in CartItem, where: i.cart_id == ^cart.id)
  defp rows(cart), do: Enum.map(items(cart), &{&1.product_id, &1.quantity})

  defp capture_queries(fun) do
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:delivest, :repo, :query], &__MODULE__.capture/4, {self(), ref})

    try do
      fun.()
      collect(ref)
    after
      :telemetry.detach(ref)
    end
  end

  def capture(_, _, %{query: query}, {pid, ref}) when pid == self(), do: send(pid, {ref, query})
  def capture(_, _, _, _), do: :ok

  defp collect(ref) do
    receive do
      {^ref, query} -> [query | collect(ref)]
    after
      0 -> []
    end
  end
end
