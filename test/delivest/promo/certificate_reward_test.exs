defmodule Delivest.Promo.CertificateRewardTest do
  use Delivest.DataCase, async: false
  import Delivest.Factory

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.Frontpad.Settings
  alias Delivest.Oms
  alias Delivest.Oms.{Carts, Orders}
  alias Delivest.Promo.CertificateReward

  setup do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Settings{api_key: "test-key"}
      }
    })

    product = insert_branch_product(branch.id, slug: "pizza", external_id: "001", price: 10_000)

    cert = %{
      "provider" => "frontpad",
      "reward" => true,
      "type" => "percent",
      "sale" => 10,
      "code" => "000012"
    }

    promo =
      insert_promotion(branch.id,
        kind: :public_code,
        rules: "then discount 10%",
        crm_certificate: cert
      )

    insert_code(promo, code: "SITE")
    {:ok, cart} = Carts.create_cart(%{session_id: Ecto.UUID.generate(), branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id, 1)
    %{branch: branch, cart: cart, promo: promo, product: product}
  end

  defp stub(response) do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.query_string == "get_certificate"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert URI.decode_query(body)["certificate"] == "000012"
      Req.Test.json(conn, response)
    end)
  end

  test "resolves scoped product prices and gifts", %{branch: branch} do
    snapshot = %{"type" => "product", "product_id" => "001", "price" => 0}
    assert {:ok, {:gift, "pizza", 1}} = CertificateReward.effect(snapshot, branch.id)

    assert {:ok, {:price, "pizza", 2500}} =
             CertificateReward.effect(%{snapshot | "price" => 2500}, branch.id)

    assert {:error, :product_not_found} = CertificateReward.effect(snapshot, insert(:branch).id)

    assert {:ok, {:amount, 50_000, :cart}} =
             CertificateReward.effect(%{"type" => "amount", "amount" => 50_000}, branch.id)
  end

  test "invalid and unavailable responses never attach the promo", %{cart: cart} do
    stub(%{"result" => "error", "error" => "api_off"})
    assert {:error, :promo_certificate_unavailable} = Oms.apply_promo_code(cart.id, "SITE")
    stub(%{"result" => "error", "error" => "invalid_certificate"})
    assert {:error, :promo_certificate_invalid} = Oms.apply_promo_code(cart.id, "SITE")
    assert is_nil(Carts.get_cart_by_id(cart.id).promo_code)
  end

  test "checkout rejects changed terms and succeeds on a later valid check", %{cart: cart} do
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
    attrs = %{"cart_id" => cart.id, "branch_id" => cart.branch_id, "fulfillment_type" => "pickup"}
    stub(%{"result" => "success", "sale" => "20"})
    assert {:error, :certificate, :promo_certificate_changed} = Orders.create_order(attrs)
    refute Repo.exists?(Oms.Order)
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, %{total_amount: 9000}} = Orders.create_order(attrs)
  end

  defp attrs(cart),
    do: %{
      "cart_id" => cart.id,
      "branch_id" => cart.branch_id,
      "fulfillment_type" => "pickup",
      "payment_method" => "cash"
    }

  test "provider throttling preserves the code and reports a retry delay", %{
    cart: cart,
    promo: promo
  } do
    stub(%{"result" => "error", "error" => "requests_limit"})
    assert {:error, {:throttled, 60_000}} = Oms.apply_promo_code(cart.id, "SITE")
    assert Repo.reload!(promo).enabled
  end

  test "a declined certificate suspends only the bound promotion before any payment", %{
    cart: cart,
    promo: promo
  } do
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
    stub(%{"result" => "error", "error" => "invalid_certificate"})

    assert {:error, :certificate, :promo_certificate_invalid} =
             Oms.create_order(attrs(cart), online: true)

    refute Repo.reload!(promo).enabled
    assert {:error, :certificate, :promo_certificate_invalid} = Oms.create_order(attrs(cart))
    refute Repo.exists?(Oms.Order)
    refute Repo.exists?(Delivest.Payments.Payment)
  end

  test "zero-price online checkout does not leave an awaiting order", %{branch: branch} do
    product = insert_branch_product(branch.id, price: 0)
    {:ok, cart} = Carts.create_cart(%{session_id: Ecto.UUID.generate(), branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id, 1)

    assert {:error, :payable, :payment_amount_changed} =
             Oms.create_order(attrs(cart), online: true)

    refute Repo.exists?(Oms.Order)
  end

  test "quick checkout waits for the slot outside the counter lock and replay skips verification",
       %{cart: cart, branch: branch, product: product} do
    provider = Delivest.Integrations.Frontpad
    old = Application.get_env(:delivest, provider)
    on_exit(fn -> Application.put_env(:delivest, provider, old) end)
    Application.put_env(:delivest, provider, request_interval_ms: 2_000)
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
    {:ok, other} = Carts.create_cart(%{session_id: Ecto.UUID.generate(), branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(other.id, product.id, 1)
    parent = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(parent, {:checking, self()})

      receive do
        :resume -> Req.Test.json(conn, %{"result" => "success", "sale" => "10"})
      after
        4000 -> flunk("another order must not wait for Frontpad")
      end
    end)

    opts = [idempotency: %{owner: "test", key: cart.id, fingerprint: "certificate"}]
    task = Task.async(fn -> Oms.create_order(attrs(cart), opts) end)
    assert_receive {:checking, pid}, 3500
    assert {:ok, %{daily_number: 1}} = Oms.create_order(attrs(other))
    send(pid, :resume)
    assert {:ok, %{daily_number: 2, id: id}} = Task.await(task)
    assert {:ok, %{id: ^id}, :replay} = Oms.create_order(attrs(cart), opts)
    refute_received {:checking, _}
  end

  test "a stop during the Frontpad check rejects checkout without writing an order",
       %{cart: cart, product: product} do
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
    parent = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(parent, {:checking_stopped_cart, self()})

      receive do
        :resume_stopped_cart -> Req.Test.json(conn, %{"result" => "success", "sale" => "10"})
      after
        4000 -> flunk("Frontpad check did not resume")
      end
    end)

    task = Task.async(fn -> Oms.create_order(attrs(cart)) end)
    assert_receive {:checking_stopped_cart, pid}, 3500
    product |> Ecto.Changeset.change(is_active: false) |> Repo.update!()
    send(pid, :resume_stopped_cart)

    assert {:error, :cart, :product_unavailable} = Task.await(task)
    refute_received {:checking_stopped_cart, _}
    refute Repo.exists?(Oms.Order)
    refute Repo.exists?(Delivest.Payments.Payment)
  end

  test "a changed snapshot before submission needs review and does not disable a valid code",
       %{cart: cart, promo: promo} do
    alias Delivest.Integrations.Crm
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
    assert {:ok, order} = Oms.create_order(attrs(cart))
    stub(%{"result" => "success", "sale" => "15"})
    generation = Crm.get_branch_settings(order.branch_id).generation

    job = %Oban.Job{
      args: %{"order_id" => order.id, "generation" => generation},
      attempt: 1,
      max_attempts: 7
    }

    assert {:cancel, :promo_certificate_changed} = Crm.SyncWorker.perform(job)
    assert %{status: :created, crm: %{status: "failed", alert: alert}} = Repo.reload!(order)
    assert is_binary(alert)
    assert Repo.reload!(promo).enabled
  end

  for {kind, rules, snapshot, response} <- [
        {:amount, "then discount 10 rub", %{"type" => "amount", "amount" => 1000},
         %{"amount" => "10"}},
        {:gift, ~s(then gift "cola"), %{"type" => "product", "product_id" => "002", "price" => 0},
         %{"product_id" => "002", "name" => "Cola", "price" => "0"}},
        {:special_price, ~s(then price "pizza" 80),
         %{"type" => "product", "product_id" => "001", "price" => 8000},
         %{"product_id" => "001", "name" => "Pizza", "price" => "80"}}
      ] do
    @kind kind
    @rules rules
    @snapshot snapshot
    @response response
    test "a rejected #{kind} reward never accepts the order or resubmits it", %{
      promo: promo,
      cart: cart
    } do
      alias Delivest.Integrations.Crm
      cola = insert_branch_product(cart.branch_id, slug: "cola", price: 3001, external_id: "002")
      if @kind == :special_price, do: Carts.add_item(cart.id, cola.id, 1)

      cert =
        Map.merge(%{"provider" => "frontpad", "reward" => true, "code" => "000012"}, @snapshot)

      promo |> Ecto.Changeset.change(crm_certificate: cert, rules: @rules) |> Repo.update!()
      Delivest.Promo.Catalog.invalidate(cart.branch_id)
      current = Map.put(@response, "result", "success")
      stub(current)
      assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
      assert {:ok, order} = Oms.create_order(attrs(cart))

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        case conn.query_string do
          "get_certificate" ->
            Req.Test.json(conn, current)

          "new_order" ->
            Req.Test.json(conn, %{
              "result" => "success",
              "order_id" => "901",
              "warnings" => %{"invalid_certificate" => true}
            })
        end
      end)

      generation = Crm.get_branch_settings(order.branch_id).generation

      job = %Oban.Job{
        args: %{"order_id" => order.id, "generation" => generation},
        attempt: 1,
        max_attempts: 7
      }

      assert :ok = Crm.SyncWorker.perform(job)
      assert {:cancel, :order_not_pending} = Crm.SyncWorker.perform(job)
      assert %{status: :cancelled, crm: %{external_id: "901"}} = Repo.reload!(order)
      refute Repo.reload!(promo).enabled
    end
  end

  for status <- [:authorized, :paid] do
    @payment_status status
    test "Frontpad rejection compensates #{status} once and never captures", %{
      cart: cart,
      promo: promo
    } do
      alias Delivest.Integrations.{Crm, Yookassa}
      alias Delivest.Payments
      Repo.insert!(%Yookassa.Settings{shop_id: "1", secret_key: "test", webhook_token: "test"})
      stub(%{"result" => "success", "sale" => "10"})
      assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
      assert {:ok, order} = Oms.create_order(attrs(cart))

      assert {:error, :promo_certificate_unverified} =
               Orders.advance_order(order, :accepted, :system)

      [payment] = Payments.list(order.id)

      payment
      |> Ecto.Changeset.change(
        method: :online,
        provider: "yookassa",
        external_id: "pay-1",
        status: @payment_status,
        amount: 8800
      )
      |> Repo.update!()

      pid = self()

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        case {conn.query_string, conn.request_path} do
          {"get_certificate", _} ->
            Req.Test.json(conn, %{"result" => "success", "sale" => "10"})

          {"new_order", _} ->
            send(pid, :submitted)

            Req.Test.json(conn, %{
              "result" => "success",
              "order_id" => 901,
              "order_number" => 17,
              "warnings" => %{"invalid_certificate" => true}
            })

          {_, "/v3/payments/pay-1"} ->
            Req.Test.json(conn, %{"id" => "pay-1", "status" => "waiting_for_capture"})

          {_, "/v3/payments/pay-1/cancel"} ->
            send(pid, :released)
            Req.Test.json(conn, %{"id" => "pay-1", "status" => "canceled"})
        end
      end)

      generation = Crm.get_branch_settings(order.branch_id).generation

      job = %Oban.Job{
        args: %{"order_id" => order.id, "generation" => generation},
        attempt: 1,
        max_attempts: 7
      }

      assert :ok = Crm.SyncWorker.perform(job)
      assert {:cancel, :order_not_pending} = Crm.SyncWorker.perform(job)
      assert_received :submitted
      refute_received :submitted
      refute Repo.reload!(promo).enabled

      assert %{
               status: :cancelled,
               crm: %{
                 external_id: "901",
                 external_number: "17",
                 last_error: "promo_certificate_invalid"
               }
             } = Repo.reload!(order)

      event = %{aggregate_id: order.id, payload: %{"to" => "cancelled"}}
      for _ <- 1..2, do: assert(:ok = Payments.OrderSubscriber.handle(event))

      if @payment_status == :authorized do
        assert_received :released
        refute_received :released
        refute Repo.exists?(Payments.Refund)
      else
        refute_received :released
        assert [%{amount: 8800}] = Repo.all(Payments.Refund)
      end
    end
  end
end
