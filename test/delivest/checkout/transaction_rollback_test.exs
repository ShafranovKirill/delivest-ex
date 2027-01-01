defmodule Delivest.Checkout.TransactionRollbackTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{Features, Funnel, Loyalty}
  alias Delivest.Checkout.Transaction
  alias Delivest.Funnel.OrderReceipt
  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Oms.{Cart, Carts, Order, Orders}
  alias Delivest.Payments.Payment
  alias Ecto.Multi

  @steps [
    :storefront_maintenance,
    :client_id,
    :cart,
    :certificate,
    :fulfillment,
    :client_order_lock,
    :priced_at,
    :pricing,
    :stops,
    :delivery,
    :timing,
    :pricing_snapshot,
    :lines,
    :payable,
    :confirmed_payment_total,
    :number,
    :analytics_cutoff,
    :order,
    :certificate_export,
    :analytics_receipts,
    :points,
    :payments,
    :collected,
    :created,
    :advanced,
    :redemptions,
    :detached_cart
  ]

  @atomic_tables ~w(
    orders order_counters order_payments loyalty_accounts loyalty_entries promo_redemptions
    advertising_order_receipts funnel_order_receipts yandex_ads_order_receipts
    domain_events event_deliveries oban_jobs audit_events
  )

  setup do
    branch = insert(:branch, is_active: true)
    product = insert_branch_product(branch.id, price: 300)
    insert_promotion(branch.id, rules: "then discount 10%")
    session_id = Ecto.UUID.generate()
    {:ok, cart} = Carts.create_cart(%{branch_id: branch.id, session_id: session_id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id)

    on_exit(fn -> Cachex.del(:cart_cache, cart.id) end)

    attrs = %{
      "cart_id" => cart.id,
      "branch_id" => branch.id,
      "session_id" => session_id,
      "fulfillment_type" => "pickup",
      "payment_method" => "cash"
    }

    opts = [
      update_client: false,
      guest_session_access: true,
      public_session_id: session_id,
      public_guest: true
    ]

    %{attrs: attrs, opts: opts, cart: cart}
  end

  for step <- @steps do
    test "failure after #{step} rolls back the entire checkout", ctx do
      multi = Transaction.multi(ctx.attrs, ctx.opts, nil)
      assert Keyword.keys(Multi.to_list(multi)) == @steps

      before = table_counts()
      cart_before = Repo.get!(Cart, ctx.cart.id)

      assert {:error, :forced_failure, :forced_rollback, _changes} =
               multi
               |> prefix_through(unquote(step))
               |> Multi.run(:forced_failure, fn _repo, _changes ->
                 {:error, :forced_rollback}
               end)
               |> Repo.transaction()

      assert table_counts() == before
      refute Repo.get_by(Order, cart_id: ctx.cart.id)
      assert Repo.get!(Cart, ctx.cart.id).session_id == cart_before.session_id
      assert Repo.get!(Cart, ctx.cart.id).staff_id == cart_before.staff_id
    end
  end

  test "legacy checkout without revision and confirmed amount retains its route", ctx do
    assert {:ok, %Order{} = order} = Orders.create_order(ctx.attrs, ctx.opts)
    assert order.cart_id == ctx.cart.id
    assert Repo.get_by!(Payment, order_id: order.id).amount == order.total_amount
    assert Repo.get!(Cart, ctx.cart.id).session_id == nil
  end

  test "rollback after the idempotency lock permits one later order and a replay", ctx do
    key = Ecto.UUID.generate()

    opts =
      Keyword.put(ctx.opts, :idempotency, %{
        owner: "guest:#{ctx.cart.session_id}",
        key: key,
        fingerprint: "same"
      })

    assert {:error, :forced_failure, :forced_rollback, _changes} =
             Transaction.multi(ctx.attrs, opts, nil)
             |> prefix_through(:idempotency)
             |> Multi.run(:forced_failure, fn _repo, _changes ->
               {:error, :forced_rollback}
             end)
             |> Repo.transaction()

    refute Repo.get_by(Order, cart_id: ctx.cart.id)
    assert {:ok, %Order{} = order} = Orders.create_order(ctx.attrs, opts)
    assert {:ok, %Order{id: id}, :replay} = Orders.create_order(ctx.attrs, opts)
    assert id == order.id
    assert Repo.aggregate(from(o in Order, where: o.cart_id == ^ctx.cart.id), :count) == 1
  end

  test "late failure restores real points, promotion, and funnel receipt", ctx do
    branch = Repo.get!(Delivest.Identity.Branch, ctx.cart.branch_id)
    client = insert(:client)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]), branches: [branch])

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      loyalty: %LoyaltySettings{
        enabled: true,
        spend_enabled: true,
        shop_enabled: true,
        max_percent: 50
      }
    })

    Cachex.del(:branch_cache, branch.id)

    {:ok, _} = Features.configure("loyalty", :franchise, true, actor: "test")
    {:ok, _} = Features.configure("loyalty", {:branch, branch.id}, true, actor: "test")
    assert Loyalty.settings(branch.id).spend_enabled
    assert Loyalty.enabled?(branch.id)

    {:ok, _} = Loyalty.adjust(staff, branch, client.id, 1, "checkout rollback")
    {:ok, _} = Features.configure("analytics_funnel", :franchise, true, actor: "test")
    {:ok, _} = Features.configure("analytics_funnel", {:branch, branch.id}, true, actor: "test")

    assert {:ok, _} =
             Funnel.capture(
               %{
                 "event_id" => Ecto.UUID.generate(),
                 "branch_id" => branch.id,
                 "event" => "visit",
                 "source_type" => "campaign",
                 "utm_source" => "rollback"
               },
               "client:" <> client.id
             )

    attrs = Map.merge(ctx.attrs, %{"customer_phone" => client.phone, "spend_points" => 1})

    opts = [
      authenticated_client_id: client.id,
      update_client: false
    ]

    before = table_counts()
    balance_before = Loyalty.balance(client.id)
    assert balance_before == 1

    assert {:error, :forced_failure, :forced_rollback, _changes} =
             Transaction.multi(attrs, opts, nil)
             |> Multi.run(:forced_failure, fn _repo, %{order: order} ->
               assert Repo.get_by!(OrderReceipt, order_id: order.id).utm_source == "rollback"

               assert Repo.aggregate(Delivest.Promo.Redemption, :count) >
                        before["promo_redemptions"]

               assert Loyalty.balance(client.id) == balance_before - 1
               {:error, :forced_rollback}
             end)
             |> Repo.transaction()

    assert table_counts() == before
    assert Loyalty.balance(client.id) == balance_before
    assert Repo.get!(Cart, ctx.cart.id).session_id == ctx.cart.session_id
  end

  defp prefix_through(multi, step) do
    # Dynamic Multi.insert/3 is represented as :run by the installed Ecto.
    # Rebuild the public operation list so a forced error can follow each step.
    operations = Multi.to_list(multi)
    index = Enum.find_index(operations, fn {name, _operation} -> name == step end)

    operations
    |> Enum.take(index + 1)
    |> Enum.reduce(Multi.new(), fn
      {name, {:run, operation}}, prefix -> Multi.run(prefix, name, operation)
    end)
  end

  defp table_counts do
    Map.new(@atomic_tables, fn table ->
      {table, Repo.query!("SELECT count(*) FROM #{table}").rows |> hd() |> hd()}
    end)
  end
end
