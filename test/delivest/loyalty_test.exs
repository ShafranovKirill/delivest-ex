defmodule Delivest.LoyaltyTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Loyalty
  alias Delivest.Loyalty.{Entry, ExpireWorker}
  alias Delivest.Net.ProductRewards
  alias Delivest.Oms.Orders

  setup do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      loyalty: %LoyaltySettings{enabled: true, per_rubles: 100, stars: 5, expire_days: 180}
    })

    client = insert(:client)
    manager = insert(:staff, role: build(:role, permissions: ["orders.update", "clients.update"]))
    insert(:staff_branch, staff: manager, branch: branch)
    manager = Repo.preload(manager, [:role, :branches])

    %{branch: branch, client: client, manager: manager}
  end

  defp order(%{branch: branch, client: client}, price \\ 25_000) do
    branch.id
    |> order_fixture(price: price, attrs: %{"customer_phone" => client.phone})
    |> Ecto.Changeset.change(client_id: client.id, fulfillment_type: :pickup)
    |> Repo.update!()
  end

  defp update_info(branch, changes) do
    BranchInfo
    |> Repo.get_by!(branch_id: branch.id)
    |> BranchInfo.changeset(changes)
    |> Repo.update!()

    Cachex.clear(:branch_cache)
  end

  defp finish(order, manager, to) do
    steps = [:accepted, :preparing, :ready, :completed]

    order =
      steps
      |> Enum.take_while(&(&1 != to))
      |> Kernel.++([to])
      |> Enum.uniq()
      |> Enum.reduce(order, fn status, acc ->
        {:ok, acc} = Orders.advance_order(acc, status, {:staff, manager})
        Repo.reload!(acc)
      end)

    deliver_events()
    order
  end

  test "stars come from the order total below the delivery, rounded down", ctx do
    order = %{order(ctx, 25_050) | delivery_amount: 0}
    settings = Loyalty.settings(ctx.branch)

    assert Loyalty.stars_for(order, settings) == 10
    assert Loyalty.stars_for(%{order | delivery_amount: 15_000}, settings) == 5
  end

  test "completing an order credits the client once", ctx do
    order = order(ctx) |> finish(ctx.manager, :completed)

    assert Loyalty.balance(ctx.client.id) == 10
    assert {:ok, nil} = Loyalty.accrue(order)
    assert Loyalty.balance(ctx.client.id) == 10
    assert [%Entry{kind: :accrual, amount: 10}] = Loyalty.history(ctx.client.id)
  end

  test "nothing is credited when the program is off", ctx do
    update_info(ctx.branch, %{"loyalty" => %{"enabled" => false}})
    order(ctx) |> finish(ctx.manager, :completed)

    assert Loyalty.balance(ctx.client.id) == 0
  end

  test "an order run by the crm is not credited", ctx do
    update_info(ctx.branch, %{
      "crm" => %{
        "enabled" => true,
        "provider" => "frontpad",
        "frontpad" => %{"api_key" => "key"}
      }
    })

    refute Loyalty.enabled?(ctx.branch.id)
  end

  test "cancelling an order after it was credited takes the stars back, never below zero",
       ctx do
    order = order(ctx) |> finish(ctx.manager, :completed)
    Repo.insert!(%Entry{client_id: ctx.client.id, kind: :adjust, amount: 0})
    Repo.update_all(Delivest.Loyalty.Account, set: [balance: 4])

    assert {:ok, %Entry{kind: :accrual_reversal, amount: -4}} = Loyalty.reverse(order)
    assert Loyalty.balance(ctx.client.id) == 0
    assert {:ok, nil} = Loyalty.reverse(order)
  end

  test "a manager corrects the balance with a reason and cannot take more than there is", ctx do
    assert {:error, :reason_required} =
             Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 50, " ")

    assert {:ok, %Entry{amount: 50}} =
             Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 50, "gift")

    assert {:ok, %Entry{amount: -50}} =
             Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, -80, "fix")

    assert Loyalty.balance(ctx.client.id) == 0
  end

  test "stars expire in the order they were credited", ctx do
    order(ctx) |> finish(ctx.manager, :completed)
    later = DateTime.add(DateTime.utc_now(), 181, :day)

    assert Loyalty.expire_due() == 0
    assert Loyalty.expire_due(later) == 10
    assert Loyalty.balance(ctx.client.id) == 0
    assert Loyalty.expire_due(later) == 0
    assert Enum.any?(Loyalty.history(ctx.client.id), &(&1.kind == :expire and &1.amount == -10))
  end

  test "expiration is bounded and subsequent calls drain due entries", ctx do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    for _ <- 1..3 do
      Repo.insert!(%Entry{
        client_id: ctx.client.id,
        branch_id: ctx.branch.id,
        kind: :adjust,
        amount: 1,
        remaining: 1,
        expires_at: now
      })
    end

    assert Loyalty.expire_due(now, 2) == 0
    assert Loyalty.due_entries?(now)
    assert Loyalty.expire_due(now, 2) == 0
    refute Loyalty.due_entries?(now)
    assert_raise ArgumentError, fn -> Loyalty.expire_due(now, 0) end
  end

  test "bounded expiration debits the ledger in successive batches", ctx do
    now = DateTime.utc_now(:second)

    for _ <- 1..3 do
      {:ok, entry} = Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 1, "credit")
      entry |> Ecto.Changeset.change(expires_at: now) |> Repo.update!()
    end

    assert Loyalty.balance(ctx.client.id) == 3
    assert Loyalty.expire_due(now, 2) == 2
    assert Loyalty.balance(ctx.client.id) == 1
    assert Loyalty.due_entries?(now)
    assert Loyalty.expire_due(now, 2) == 1
    assert Loyalty.balance(ctx.client.id) == 0
    refute Loyalty.due_entries?(now)
  end

  test "concurrent expiration debits one entry once", ctx do
    now = DateTime.utc_now(:second)
    {:ok, entry} = Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 1, "credit")
    entry |> Ecto.Changeset.change(expires_at: now) |> Repo.update!()

    results =
      1..2
      |> Task.async_stream(fn _ -> Loyalty.expire_due(now, 1) end, timeout: :infinity)
      |> Enum.map(fn {:ok, amount} -> amount end)

    assert Enum.sort(results) == [0, 1]
    assert Loyalty.balance(ctx.client.id) == 0
    assert Enum.count(Loyalty.history(ctx.client.id), &(&1.kind == :expire)) == 1
  end

  test "single and bulk reward edits recheck grants for all product owners", ctx do
    other = insert(:branch)
    product = insert_branch_product(ctx.branch.id)
    {:ok, _} = Delivest.Relations.create_relation(Repo, "Branch", other.id, "Product", product.id)
    editor = insert(:staff, role: insert(:role, permissions: ["promotions.update"]))
    insert(:staff_branch, staff: editor, branch: ctx.branch)
    grant = insert(:staff_branch, staff: editor, branch: other)
    stale = Repo.preload(editor, :branches, force: true)
    Repo.delete!(grant)
    attrs = %{"stars_reward" => "10"}

    assert {:error, :forbidden} =
             ProductRewards.set_product(stale, ctx.branch.id, product.id, attrs)

    assert {:error, :forbidden} =
             ProductRewards.set_products(stale, ctx.branch.id, %{product.id => attrs})

    assert Repo.reload!(product).stars_reward == product.stars_reward
    insert(:staff_branch, staff: editor, branch: other)

    assert {:ok, %{stars_reward: 10}} =
             ProductRewards.set_product(editor, ctx.branch.id, product.id, attrs)
  end

  test "bulk product loyalty settings reject foreign product and roll back", ctx do
    product = insert_branch_product(ctx.branch.id, price: 25_000)
    original = Repo.reload!(product).stars_reward
    foreign = insert(:branch)
    foreign_product = insert_branch_product(foreign.id, price: 25_000)
    editor = insert(:staff, role: insert(:role, permissions: ["promotions.update"]))
    insert(:staff_branch, staff: editor, branch: ctx.branch)

    assert {:error, _} =
             ProductRewards.set_products(editor, ctx.branch.id, %{
               product.id => %{"stars_reward" => "10"},
               foreign_product.id => %{"stars_reward" => "20"}
             })

    assert Repo.reload!(product).stars_reward == original
  end

  test "bulk product loyalty settings reject missing permission", ctx do
    product = insert_branch_product(ctx.branch.id, price: 25_000)
    reader = insert(:staff, role: insert(:role, permissions: ["orders.read"]))
    insert(:staff_branch, staff: reader, branch: ctx.branch)

    assert {:error, :forbidden} =
             ProductRewards.set_products(reader, ctx.branch.id, %{
               product.id => %{"stars_reward" => "10"}
             })
  end

  test "bulk product loyalty settings save authorized products", ctx do
    product = insert_branch_product(ctx.branch.id, price: 25_000)
    editor = insert(:staff, role: insert(:role, permissions: ["promotions.update"]))
    insert(:staff_branch, staff: editor, branch: ctx.branch)

    assert {:ok, _} =
             ProductRewards.set_products(editor, ctx.branch.id, %{
               product.id => %{"stars_reward" => "10"}
             })

    assert Repo.reload!(product).stars_reward == 10
  end

  test "expiry worker snoozes until even zero-balance due entries are drained", ctx do
    now = DateTime.add(DateTime.utc_now(:second), -1, :day)

    for _ <- 1..101 do
      Repo.insert!(%Entry{
        client_id: ctx.client.id,
        branch_id: ctx.branch.id,
        kind: :adjust,
        amount: 1,
        remaining: 1,
        expires_at: now
      })
    end

    assert {:snooze, 1} = ExpireWorker.perform(%Oban.Job{})
    assert Loyalty.due_entries?()
    assert {:ok, 0} = ExpireWorker.perform(%Oban.Job{})
    refute Loyalty.due_entries?()
  end

  test "the summary adds up what was issued and what is still owed", ctx do
    order(ctx) |> finish(ctx.manager, :completed)
    {:ok, _} = Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 5, "gift")

    assert %{issued: 15, liability: 15, expired: 0, reversed: 0} = Loyalty.summary(ctx.branch.id)
  end

  test "product bonus adds to the rate and the promise is fixed at checkout", ctx do
    product = insert_branch_product(ctx.branch.id, price: 25_000, stars_reward: 200)

    {:ok, cart} =
      Delivest.Oms.Carts.create_cart(%{
        session_id: Ecto.UUID.generate(),
        branch_id: ctx.branch.id
      })

    {:ok, _, view} = Delivest.Oms.Carts.add_item(cart.id, product.id, 2)
    assert view.base_stars == 25
    assert view.product_stars == 400
    assert view.points_earned == 425
    assert [%{stars_reward: 200}] = view.items

    {:ok, order} =
      Orders.create_order(%{
        "cart_id" => cart.id,
        "branch_id" => ctx.branch.id,
        "customer_phone" => ctx.client.phone,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash"
      })

    assert order.points_earned == 425
    product |> Ecto.Changeset.change(stars_reward: 1) |> Repo.update!()
    update_info(ctx.branch, %{"loyalty" => %{"stars" => 1}})
    order |> finish(ctx.manager, :completed)
    assert Loyalty.balance(ctx.client.id) == 425
  end

  describe "paying with stars" do
    setup ctx do
      update_info(ctx.branch, %{"loyalty" => %{"spend_enabled" => true, "max_percent" => 50}})
      {:ok, _} = Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 100, "welcome")
      :ok
    end

    defp place(ctx, stars, price \\ 30_000) do
      product = insert_branch_product(ctx.branch.id, price: price)

      {:ok, cart} =
        Delivest.Oms.Carts.create_cart(%{
          session_id: Ecto.UUID.generate(),
          branch_id: ctx.branch.id
        })

      {:ok, _, _} = Delivest.Oms.Carts.add_item(cart.id, product.id, 1)

      Orders.create_order(%{
        "cart_id" => cart.id,
        "branch_id" => ctx.branch.id,
        "customer_phone" => ctx.client.phone,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash",
        "spend_points" => stars
      })
    end

    test "takes stars off the total and the balance, in the items too", ctx do
      assert {:ok, order} = place(ctx, 100)

      assert order.points_spent == 100
      assert order.total_amount == 20_000
      assert order.discount_amount == 10_000
      assert Loyalty.balance(ctx.client.id) == 0
      order = Repo.preload(order, :items, force: true)
      assert Enum.sum(Enum.map(order.items, &(&1.price * &1.quantity))) == 20_000
    end

    test "refuses more than the share of the order allows", ctx do
      {:ok, _} = Loyalty.adjust(ctx.manager, ctx.branch, ctx.client.id, 100, "more")
      assert {:error, _step, :points_over_limit} = place(ctx, 160)
      assert Loyalty.balance(ctx.client.id) == 200
    end

    test "refuses more than the balance", ctx do
      assert {:error, _step, :insufficient_points} = place(ctx, 101, 100_000)
    end

    test "refuses when spending is off", ctx do
      update_info(ctx.branch, %{"loyalty" => %{"spend_enabled" => false}})
      assert {:error, _step, :points_unavailable} = place(ctx, 10)
    end

    test "limits stars after a promo code, spends once on replay and refunds once", ctx do
      update_info(ctx.branch, %{"loyalty" => %{"max_percent" => 100}})
      promo = insert_promotion(ctx.branch.id, kind: :public_code, rules: "then discount 50%")
      insert_code(promo, code: "HALF")
      product = insert_branch_product(ctx.branch.id, price: 20_000)

      {:ok, cart} =
        Delivest.Oms.Carts.create_cart(%{
          session_id: Ecto.UUID.generate(),
          branch_id: ctx.branch.id
        })

      {:ok, _, _} = Delivest.Oms.Carts.add_item(cart.id, product.id, 1)
      {:ok, _} = Delivest.Oms.apply_promo_code(cart.id, "HALF")

      attrs = %{
        "cart_id" => cart.id,
        "branch_id" => ctx.branch.id,
        "customer_phone" => ctx.client.phone,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash",
        "spend_points" => 100
      }

      opts = [idempotency: %{owner: "client:#{ctx.client.id}", key: cart.id, fingerprint: "same"}]
      assert {:ok, order} = Orders.create_order(attrs, opts)
      assert order.total_amount == 100
      assert order.points_spent == 99
      assert order.discount_amount == 19_900
      assert {:ok, replay, :replay} = Orders.create_order(attrs, opts)
      assert replay.id == order.id
      assert Loyalty.balance(ctx.client.id) == 1

      {:ok, order} =
        Orders.cancel_order(order, {:staff, ctx.manager}, %{"cancel_reason" => "client"})

      deliver_events()
      assert {:ok, nil} = Loyalty.refund(order)
      assert Loyalty.balance(ctx.client.id) == 100
    end

    test "reapplying stars never takes a fractional star or the last ruble" do
      for {amount, spent} <- [{0, 0}, {1, 0}, {99, 0}, {100, 0}, {199, 0}, {200, 1}, {299, 1}] do
        result = %Delivest.Promo.Result{
          total: amount,
          lines: [%Delivest.Promo.Line{total: amount}]
        }

        assert {:ok, priced} = Loyalty.Redeem.reapply(result, 10)
        assert priced.points == spent
        assert priced.total == amount - spent * 100
      end
    end

    test "cancelling gives the stars back once", ctx do
      {:ok, order} = place(ctx, 100)

      {:ok, order} =
        Orders.cancel_order(order, {:staff, ctx.manager}, %{"cancel_reason" => "client"})

      deliver_events()

      assert Loyalty.balance(ctx.client.id) == 100
      assert {:ok, nil} = Loyalty.refund(order)
      assert Loyalty.balance(ctx.client.id) == 100
    end

    test "completing credits stars only for the part paid with money", ctx do
      {:ok, order} = place(ctx, 100, 50_000)
      finish(order, ctx.manager, :completed)

      assert Loyalty.balance(ctx.client.id) == 20
    end

    test "editing the items of such an order is closed", ctx do
      {:ok, order} = place(ctx, 100)
      assert {:error, :with_points} = Delivest.Oms.OrderLock.check(order, :items)
    end
  end
end
