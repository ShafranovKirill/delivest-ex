defmodule DelivestWeb.Client.OnlineOrderTest do
  # Shares global YooKassa settings and provider health rows with other suites.
  use DelivestWeb.ConnCase, async: false

  import Ecto.Query
  import Delivest.Factory

  alias Delivest.Events.Event
  alias Delivest.Features
  alias Delivest.Identity.Branch.{BranchInfo, PaymentSettings}
  alias Delivest.Integrations.{Health, Yookassa}
  alias Delivest.Oms.{Order, OrderFlow}
  alias Delivest.Payments
  alias Delivest.Repo

  setup %{conn: conn} do
    branch = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      payments: %PaymentSettings{online: true}
    })

    Repo.insert!(%Yookassa.Settings{
      shop_id: "506751",
      secret_key: "k",
      webhook_token: "hook-token"
    })

    Repo.insert!(%Health.Status{
      provider: "yookassa",
      status: :ok,
      checked_at: DateTime.utc_now()
    })

    product = insert_branch_product(branch.id, price: 300)
    ip = "client-#{System.unique_integer([:positive])}"
    conn = put_req_header(conn, "x-forwarded-for", "spoofed, #{ip}")

    conn = post(conn, ~p"/client/branches/#{branch.id}/select")

    assert json_response(conn, 200)["data"]["branch_info"]["payment_methods"]
           |> Enum.member?("online")

    conn = recycle_with_headers(conn)

    conn = get(conn, ~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]
    conn = post(recycle_with_headers(conn), ~p"/client/cart/#{cart_id}/items/#{product.id}")
    assert json_response(conn, 200)

    %{conn: recycle_with_headers(conn), branch: branch, cart_id: cart_id}
  end

  defp recycle_with_headers(conn) do
    forwarded = get_req_header(conn, "x-forwarded-for")
    conn |> recycle() |> put_req_header("x-forwarded-for", Enum.join(forwarded, ","))
  end

  defp params(branch, cart_id) do
    %{
      "cart_id" => cart_id,
      "branch_id" => branch.id,
      "fulfillment_type" => "pickup",
      "payment_method" => "online",
      "customer_phone" => build(:client).phone,
      "customer_name" => "Иван"
    }
  end

  defp stub_yookassa(test_pid) do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test_pid,
        {:yookassa, conn.request_path, conn.req_headers,
         if(body == "", do: %{}, else: Jason.decode!(body))}
      )

      Req.Test.json(conn, %{
        "id" => "2d9c4d8e-000f-5000-9000-1f9a3b7c1e11",
        "status" => "pending",
        "confirmation" => %{
          "type" => "redirect",
          "confirmation_url" => "https://yoomoney.ru/checkout/payments/v2/contract?orderId=2d9c"
        }
      })
    end)
  end

  test "payment confirmation rolls back the payment and order when opening fails", ctx do
    stub_yookassa(self())

    data =
      ctx.conn
      |> post(~p"/client/orders", params(ctx.branch, ctx.cart_id))
      |> json_response(200)
      |> Map.fetch!("data")

    order = Repo.get!(Order, data["id"])
    [payment] = Payments.list(order.id)
    events_before = Repo.aggregate(from(e in Event, where: e.aggregate_id == ^order.id), :count)

    remote = %{
      "id" => payment.external_id,
      "status" => "succeeded",
      "amount" => %{"value" => "3.00", "currency" => "RUB"}
    }

    fail_after_payment = fn repo, locked_order ->
      {:ok, _} =
        locked_order
        |> Ecto.Changeset.change(awaiting_payment: false)
        |> repo.update()

      {:error, :opening_failed}
    end

    assert {:error, :opening_failed} =
             Delivest.Checkout.PaymentConfirmation.apply_remote(remote, fail_after_payment)

    assert %{awaiting_payment: true, status: :created} = Repo.get!(Order, order.id)
    assert [%{status: :pending}] = Payments.list(order.id)

    assert Repo.aggregate(from(e in Event, where: e.aggregate_id == ^order.id), :count) ==
             events_before
  end

  test "Android retries a confirmed decline with one new attempt on the same order", ctx do
    alias Delivest.Payments.Online
    stub_yookassa(self())
    client = insert(:client)

    first =
      ctx.conn
      |> post(~p"/client/orders", params(ctx.branch, ctx.cart_id))
      |> json_response(200)
      |> Map.fetch!("data")

    order =
      Repo.get!(Order, first["id"])
      |> Ecto.Changeset.change(checkout_platform: :android, client_id: client.id)
      |> Repo.update!()

    [payment] = Payments.list(order.id)

    canceled = %{
      "id" => payment.external_id,
      "status" => "canceled",
      "amount" => %{"value" => "3.00", "currency" => "RUB"}
    }

    assert {:ok, :attempt_declined} = Online.apply_remote(canceled)
    assert %{status: :created, awaiting_payment: true} = Repo.get!(Order, order.id)
    assert Online.retry_available?(order)

    replacement = "2d9c4d8e-000f-5000-9000-1f9a3b7c1e12"
    url = "https://yoomoney.ru/checkout/retry"

    Req.Test.stub(Delivest.HTTP.Client, fn
      %{method: "GET"} = conn ->
        Req.Test.json(conn, canceled)

      %{method: "POST"} = conn ->
        send(self(), :created_replacement)

        Req.Test.json(conn, %{
          "id" => replacement,
          "status" => "pending",
          "confirmation" => %{"type" => "redirect", "confirmation_url" => url}
        })
    end)

    assert {:ok, ^url} = Online.retry(order)
    assert {:ok, ^url} = Online.retry(order)
    assert_received :created_replacement
    refute_received :created_replacement

    assert [%{status: :cancelled}, %{external_id: ^replacement, status: :pending}] =
             Enum.sort_by(Payments.list(order.id), & &1.status)

    refute Online.retry_available?(order)
    assert Repo.get!(Order, order.id).id == first["id"]
  end

  test "a full discount leaves one payable ruble and one payment on replay", ctx do
    insert_promotion(ctx.branch.id, rules: "then discount 100%")
    stub_yookassa(self())
    payload = params(ctx.branch, ctx.cart_id)
    conn = put_req_header(ctx.conn, "idempotency-key", ctx.cart_id)

    for _ <- 1..2 do
      body = conn |> post(~p"/client/orders", payload) |> json_response(200)

      assert %{"total_amount" => 100, "discount_amount" => 200, "awaiting_payment" => true} =
               body["data"]
    end

    assert_received {:yookassa, "/v3/payments", _, %{"amount" => %{"value" => "1.00"}}}
    refute_received {:yookassa, _, _, _}
    assert [order] = Repo.all(Order)
    assert [%{amount: 100, status: :pending}] = Payments.list(order.id)
  end

  test "an online order waits for the hold and returns the payment page", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    stub_yookassa(self())

    body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)

    assert %{
             "payment_method" => "online",
             "awaiting_payment" => true,
             "status" => "created",
             "payment" => %{"confirmation_url" => "https://yoomoney.ru/checkout" <> _}
           } = body["data"]

    assert_received {:yookassa, path, headers, request}
    assert String.ends_with?(path, "/payments")
    assert request["capture"] == false
    assert request["amount"] == %{"value" => "3.00", "currency" => "RUB"}
    assert request["confirmation"]["type"] == "redirect"
    assert request["confirmation"]["return_url"] =~ body["data"]["id"]

    order = Repo.get!(Order, body["data"]["id"])
    [payment] = Payments.list(order.id)
    assert {"idempotence-key", payment.id} in headers
    assert %{method: :online, status: :pending, provider: "yookassa", amount: 300} = payment
    assert payment.external_id == "2d9c4d8e-000f-5000-9000-1f9a3b7c1e11"

    refute Repo.exists?(
             from(e in Event, where: e.type == "order.created" and e.aggregate_id == ^order.id)
           )
  end

  test "keyed payment timeout reconciles the original order and payment without another POST", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    Req.Test.stub(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :timeout))
    conn = put_req_header(conn, "idempotency-key", cart_id)
    payload = params(branch, cart_id)

    assert %{"error" => "payment_unavailable"} =
             conn |> post(~p"/client/orders", payload) |> contract_json_response(502)

    assert [%Order{status: :created, awaiting_payment: true} = order] = Repo.all(Order)
    assert [payment] = Payments.list(order.id)

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.method == "GET"
      assert conn.request_path == "/v3/payments"
      send(self(), :payment_lookup)

      Req.Test.json(conn, %{
        "items" => [
          %{
            "id" => "original",
            "metadata" => %{"payment_id" => payment.id, "order_id" => order.id},
            "amount" => %{"value" => "3.00", "currency" => "RUB"},
            "status" => "pending",
            "confirmation" => %{"confirmation_url" => "https://yoomoney.ru/checkout/original"}
          }
        ]
      })
    end)

    response =
      conn
      |> recycle_with_headers()
      |> put_req_header("idempotency-key", cart_id)
      |> post(~p"/client/orders", payload)
      |> json_response(200)

    assert response["data"]["id"] == order.id
    assert response["data"]["payment"]["confirmation_url"] =~ "https://yoomoney.ru/checkout"
    assert_received :payment_lookup

    conn
    |> recycle_with_headers()
    |> put_req_header("idempotency-key", cart_id)
    |> post(~p"/client/orders", payload)
    |> json_response(200)

    refute_received :payment_lookup
    assert Repo.aggregate(Order, :count) == 1
    assert [%{id: payment_id}] = Payments.list(order.id)
    assert payment_id == payment.id

    refute Repo.exists?(
             from(e in Event, where: e.type == "order.created" and e.aggregate_id == ^order.id)
           )
  end

  test "a definite rejection of a keyed payment does not trigger an endless lookup", ctx do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.method == "POST"
      conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"type" => "error"})
    end)

    conn = put_req_header(ctx.conn, "idempotency-key", ctx.cart_id)
    payload = params(ctx.branch, ctx.cart_id)

    assert %{"error" => "payment_unavailable"} =
             conn |> post(~p"/client/orders", payload) |> contract_json_response(502)

    [order] = Repo.all(Order)
    [payment] = Payments.list(order.id)
    refute payment.details["provider_attempted_at"]
    later = DateTime.add(DateTime.utc_now(), 16, :minute)
    assert [] = Delivest.Payments.Online.PollWorker.poll(later)
    assert [{_, {:ok, _}}] = Delivest.Payments.Online.PollWorker.abandon(later)
    assert Repo.reload!(order).status == :cancelled
  end

  test "a process crash after provider success is recovered without a second POST", ctx do
    alias Delivest.Payments.Online

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"type" => "error"})
    end)

    assert %{"error" => "payment_unavailable"} =
             ctx.conn
             |> put_req_header("idempotency-key", ctx.cart_id)
             |> post(~p"/client/orders", params(ctx.branch, ctx.cart_id))
             |> contract_json_response(502)

    [order] = Repo.all(Order)
    [payment] = Payments.list(order.id)
    calls = start_supervised!({Agent, fn -> %{post: 0, get: 0} end})
    remote_id = "recovered-#{payment.id}"
    url = "https://pay.example/recovered"

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.method == "POST"
      Agent.update(calls, &Map.update!(&1, :post, fn n -> n + 1 end))
      # The remote provider has accepted the request; this worker disappears
      # before it can persist the returned provider ID.
      Process.exit(self(), :kill)
    end)

    pid =
      spawn(fn ->
        receive do
          :go -> Online.start(order)
        end
      end)

    monitor = Process.monitor(pid)
    :ok = Req.Test.allow(Delivest.HTTP.Client, self(), pid)
    send(pid, :go)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000

    assert %{external_id: nil, status: :pending, details: %{"provider_attempted_at" => _}} =
             Repo.reload!(payment)

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.method == "GET"
      Agent.update(calls, &Map.update!(&1, :get, fn n -> n + 1 end))

      Req.Test.json(conn, %{
        "items" => [
          %{
            "id" => remote_id,
            "metadata" => %{"payment_id" => payment.id, "order_id" => order.id},
            "amount" => %{"value" => "3.00", "currency" => "RUB"},
            "status" => "pending",
            "confirmation" => %{"confirmation_url" => url}
          }
        ]
      })
    end)

    assert {:ok, ^url} = Online.start(order)
    assert %{external_id: ^remote_id, status: :pending} = Repo.reload!(payment)
    assert %{post: 1, get: 1} = Agent.get(calls, & &1)
  end

  test "cancellation during provider creation still binds and releases a late hold", ctx do
    alias Delivest.Payments.Online

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"type" => "error"})
    end)

    assert %{"error" => "payment_unavailable"} =
             ctx.conn
             |> put_req_header("idempotency-key", ctx.cart_id)
             |> post(~p"/client/orders", params(ctx.branch, ctx.cart_id))
             |> contract_json_response(502)

    [order] = Repo.all(Order)
    [payment] = Payments.list(order.id)
    id = "late-#{payment.id}"
    parent = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      cond do
        conn.method == "POST" and conn.request_path == "/v3/payments" ->
          send(parent, {:provider_created, self()})

          receive do
            :provider_reply -> :ok
          end

          Req.Test.json(conn, %{
            "id" => id,
            "status" => "waiting_for_capture",
            "amount" => %{"value" => "3.00", "currency" => "RUB"}
          })

        conn.method == "POST" and String.ends_with?(conn.request_path, "/cancel") ->
          send(parent, :provider_cancelled)
          Req.Test.json(conn, %{"id" => id, "status" => "canceled"})

        true ->
          Req.Test.json(conn, %{"id" => id, "status" => "waiting_for_capture"})
      end
    end)

    pid =
      spawn(fn ->
        receive do
          :go -> send(parent, {:started, Online.start(order)})
        end
      end)

    :ok = Req.Test.allow(Delivest.HTTP.Client, self(), pid)
    send(pid, :go)
    assert_receive {:provider_created, ^pid}, 5_000
    assert {:ok, _} = Delivest.Oms.Orders.cancel_by_client(order.session_id, nil, order.id)
    send(pid, :provider_reply)
    assert_receive {:started, {:ok, nil}}, 5_000
    assert_receive :provider_cancelled, 5_000

    assert %{external_id: ^id, status: :cancelled, details: %{"released" => true}} =
             Repo.reload!(payment)
  end

  test "the customer gets the payment page again for an unpaid order", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    stub_yookassa(self())
    body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
    id = body["data"]["id"]

    assert %{"data" => %{"confirmation_url" => "https://yoomoney.ru/checkout" <> _}} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders/#{id}/pay")
             |> json_response(200)

    order = Repo.get!(Order, id)

    {:ok, _} =
      Delivest.Oms.Orders.advance_order(order, :cancelled, :client,
        attrs: %{cancel_reason: :client}
      )

    assert %{"error" => "order_not_awaiting_payment"} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders/#{id}/pay")
             |> contract_json_response(422)
  end

  test "the operator cannot take an unpaid order into work", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    stub_yookassa(self())
    body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
    order = Repo.get!(Order, body["data"]["id"])

    assert {:ignored, :awaiting_payment} = OrderFlow.steps(order, :accepted, :crm)

    assert {:error, :awaiting_payment} =
             OrderFlow.steps(order, :accepted, {:staff, insert(:staff)})

    assert {:ok, [{:created, :cancelled}]} = OrderFlow.steps(order, :cancelled, :client)
  end

  test "the customer cancels an order that is not paid yet", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    stub_yookassa(self())
    body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
    id = body["data"]["id"]

    conn = recycle_with_headers(conn)

    assert %{"data" => %{"status" => "cancelled"}} =
             conn |> post(~p"/client/orders/#{id}/cancel") |> json_response(200)

    assert [%{status: :cancelled}] = Payments.list(id)
  end

  test "a provider error leaves the payment available for reconciliation", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"type" => "error"})
    end)

    assert %{"error" => "payment_unavailable"} =
             conn
             |> post(~p"/client/orders", params(branch, cart_id))
             |> contract_json_response(502)

    assert [%Order{status: :created, awaiting_payment: true}] = Repo.all(Order)

    assert [] =
             Delivest.Payments.Online.PollWorker.abandon(
               DateTime.add(DateTime.utc_now(), 16, :minute)
             )
  end

  describe "yookassa webhook" do
    setup %{conn: conn, branch: branch, cart_id: cart_id} do
      stub_yookassa(self())
      body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
      order = Repo.get!(Order, body["data"]["id"])
      [payment] = Payments.list(order.id)
      token = Yookassa.get_settings().webhook_token

      %{order: order, payment: payment, token: token, external_id: payment.external_id}
    end

    defp remote(external_id, status, value \\ "3.00") do
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{
          "id" => external_id,
          "status" => status,
          "amount" => %{"value" => value, "currency" => "RUB"}
        })
      end)
    end

    defp notify(conn, token, event, external_id) do
      conn =
        post(conn, "/integrations/yookassa/#{token}", %{
          "event" => event,
          "object" => %{"id" => external_id}
        })

      assert json_response(conn, 200)
      Oban.drain_queue(queue: :default, with_safety: false)
    end

    test "the hold releases the order to the kitchen and the crm", ctx do
      remote(ctx.external_id, "waiting_for_capture")
      notify(ctx.conn, ctx.token, "payment.waiting_for_capture", ctx.external_id)

      order = Repo.get!(Order, ctx.order.id)
      refute order.awaiting_payment
      assert [%{status: :authorized}] = Payments.list(order.id)

      assert Repo.exists?(
               from(e in Event, where: e.type == "order.created" and e.aggregate_id == ^order.id)
             )
    end

    test "a payment started before disable still settles from its callback", ctx do
      assert {:ok, _} =
               Features.configure("integration_yookassa", :franchise, false, actor: "test")

      refute Yookassa.ready?()
      remote(ctx.external_id, "waiting_for_capture")
      notify(ctx.conn, ctx.token, "payment.waiting_for_capture", ctx.external_id)

      assert [%{status: :authorized}] = Payments.list(ctx.order.id)
      refute Repo.get!(Order, ctx.order.id).awaiting_payment
    end

    test "a payment notification completes an existing order during maintenance", ctx do
      {:ok, _} = Delivest.Franchise.SettingsStore.save(%{maintenance_enabled: true})
      remote(ctx.external_id, "waiting_for_capture")
      notify(ctx.conn, ctx.token, "payment.waiting_for_capture", ctx.external_id)

      refute Repo.get!(Order, ctx.order.id).awaiting_payment
      assert [%{status: :authorized}] = Payments.list(ctx.order.id)
    end

    test "a repeated notification changes nothing", ctx do
      remote(ctx.external_id, "waiting_for_capture")
      notify(ctx.conn, ctx.token, "payment.waiting_for_capture", ctx.external_id)
      notify(ctx.conn, ctx.token, "payment.waiting_for_capture", ctx.external_id)

      count =
        Repo.aggregate(
          from(e in Event, where: e.type == "order.created" and e.aggregate_id == ^ctx.order.id),
          :count
        )

      assert count == 1
    end

    test "an amount that differs from the hold is not accepted", ctx do
      remote(ctx.external_id, "waiting_for_capture", "1.00")
      notify(ctx.conn, ctx.token, "payment.waiting_for_capture", ctx.external_id)

      assert Repo.get!(Order, ctx.order.id).awaiting_payment
      assert [%{status: :pending}] = Payments.list(ctx.order.id)
    end

    test "a payment in another currency is not accepted", ctx do
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{
          "id" => ctx.external_id,
          "status" => "succeeded",
          "amount" => %{"value" => "3.00", "currency" => "USD"}
        })
      end)

      assert {:error, :amount_mismatch} = Delivest.Payments.Online.sync(ctx.external_id)
      assert [%{status: :pending}] = Payments.list(ctx.order.id)
    end

    test "a canceled payment of an unpaid order cancels the order", ctx do
      remote(ctx.external_id, "canceled")
      notify(ctx.conn, ctx.token, "payment.canceled", ctx.external_id)

      assert %{status: :cancelled, cancel_reason: :not_paid} = Repo.get!(Order, ctx.order.id)
      assert [%{status: :cancelled}] = Payments.list(ctx.order.id)
    end

    test "a wrong token is turned away", ctx do
      conn =
        post(ctx.conn, "/integrations/yookassa/wrong", %{
          "event" => "payment.succeeded",
          "object" => %{"id" => "x"}
        })

      assert json_response(conn, 404)
    end

    test "the poller picks up a payment the webhook missed", ctx do
      remote(ctx.external_id, "waiting_for_capture")
      later = DateTime.add(DateTime.utc_now(), 300, :second)

      assert [{_id, {:ok, :authorized}}] = Delivest.Payments.Online.PollWorker.poll(later)
      refute Repo.get!(Order, ctx.order.id).awaiting_payment
    end
  end

  describe "capture and release" do
    setup %{conn: conn, branch: branch, cart_id: cart_id} do
      stub_yookassa(self())
      body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
      order = Repo.get!(Order, body["data"]["id"])
      [payment] = Payments.list(order.id)

      %{conn: conn, order: order, payment: payment, id: payment.external_id}
    end

    defp drain do
      Oban.drain_queue(queue: :default, with_safety: false)
      Oban.drain_queue(queue: :events, with_safety: false)
      Oban.drain_queue(queue: :payments, with_safety: false)
      Oban.drain_queue(queue: :events, with_safety: false)
      Oban.drain_queue(queue: :fiscal, with_safety: false)
    end

    defp remote_api(test_pid, id, status, refund_amount \\ "3.00") do
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:remote, conn.method, conn.request_path, conn.req_headers, raw})

        cond do
          String.ends_with?(conn.request_path, "/refunds") ->
            Req.Test.json(conn, %{
              "id" => "refund-1",
              "status" => "pending",
              "payment_id" => id,
              "amount" => %{"value" => refund_amount, "currency" => "RUB"}
            })

          String.contains?(conn.request_path, "/refunds/") ->
            Req.Test.json(conn, %{
              "id" => "refund-1",
              "status" => "succeeded",
              "payment_id" => id,
              "amount" => %{"value" => refund_amount, "currency" => "RUB"}
            })

          true ->
            remote_status =
              cond do
                String.ends_with?(conn.request_path, "/capture") -> "succeeded"
                String.ends_with?(conn.request_path, "/cancel") -> "canceled"
                true -> status
              end

            Req.Test.json(conn, %{
              "id" => id,
              "status" => remote_status,
              "amount" => %{"value" => "3.00", "currency" => "RUB"}
            })
        end
      end)
    end

    defp hold(ctx) do
      remote_api(self(), ctx.id, "waiting_for_capture")
      {:ok, _} = Delivest.Payments.Online.sync(ctx.id)
      Repo.get!(Order, ctx.order.id)
    end

    test "accepting the order captures the hold", ctx do
      order = hold(ctx)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

      insert(:staff_branch,
        staff: staff,
        branch: Repo.get!(Delivest.Identity.Branch, order.branch_id)
      )

      assert {:ok, _} = Delivest.Oms.Orders.advance_order(order, :accepted, {:staff, staff})
      drain()

      assert_received {:remote, "POST", path, headers, _raw}
      assert String.ends_with?(path, "/payments/#{ctx.id}/capture")
      assert {"idempotence-key", ctx.payment.id <> ":capture"} in headers
      assert [%{status: :paid, paid_at: %DateTime{}}] = Payments.list(order.id)
    end

    test "hold then capture publishes the new order once", ctx do
      :ok = Delivest.Oms.Orders.subscribe(ctx.order.branch_id)
      _order = hold(ctx)

      assert_receive {Delivest.Oms.Orders, [:order, :created], %Order{id: id}}, 1_000
      assert id == ctx.order.id

      remote_api(self(), ctx.id, "succeeded")
      assert {:ok, :paid} = Delivest.Payments.Online.sync(ctx.id)
      refute_receive {Delivest.Oms.Orders, [:order, :created], %Order{}}, 100
    end

    test "a failed capture POST is reconciled from the provider", ctx do
      order = hold(ctx)

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(self(), {:remote, conn.method, conn.request_path})

        if conn.method == "POST" do
          Req.Test.transport_error(conn, :timeout)
        else
          Req.Test.json(conn, %{
            "id" => ctx.id,
            "status" => "succeeded",
            "amount" => %{"value" => "3.00", "currency" => "RUB"}
          })
        end
      end)

      assert :ok = Delivest.Payments.Online.capture(order, hd(Payments.list(order.id)))
      assert_received {:remote, "POST", _}
      assert_received {:remote, "GET", _}
      assert [%{status: :paid, amount: 300}] = Payments.list(order.id)
    end

    test "a timed out release confirms cancellation before marking it released", ctx do
      _order = hold(ctx)
      payment = hd(Payments.list(ctx.order.id))
      calls = start_supervised!({Agent, fn -> %{get: 0, post: 0} end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        case conn.method do
          "POST" ->
            Agent.update(calls, &Map.update!(&1, :post, fn n -> n + 1 end))
            Req.Test.transport_error(conn, :timeout)

          "GET" ->
            Agent.update(calls, &Map.update!(&1, :get, fn n -> n + 1 end))

            status =
              if Agent.get(calls, & &1.get) == 1, do: "waiting_for_capture", else: "canceled"

            Req.Test.json(conn, %{"id" => ctx.id, "status" => status})
        end
      end)

      assert :ok = Delivest.Payments.Online.release(payment)
      assert %{post: 1, get: 2} = Agent.get(calls, & &1)
      assert [%{details: %{"released" => true}}] = Payments.list(ctx.order.id)
    end

    test "release rejects a provider response for another payment", ctx do
      _order = hold(ctx)
      payment = hd(Payments.list(ctx.order.id))

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        assert conn.method == "GET"
        Req.Test.json(conn, %{"id" => "another-payment", "status" => "canceled"})
      end)

      assert {:error, :payment_id_mismatch} = Delivest.Payments.Online.release(payment)
      refute Repo.reload!(payment).details["released"]
    end

    test "cancelling the order releases the hold", ctx do
      order = hold(ctx)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

      insert(:staff_branch,
        staff: staff,
        branch: Repo.get!(Delivest.Identity.Branch, order.branch_id)
      )

      assert {:ok, _} =
               Delivest.Oms.Orders.cancel_order(order, {:staff, staff}, %{
                 "cancel_reason" => "other"
               })

      drain()

      assert_received {:remote, "POST", path, _headers, _raw}
      assert String.ends_with?(path, "/cancel")
      assert [%{status: :cancelled, details: %{"released" => true}}] = Payments.list(order.id)
    end

    test "a hold that arrives after the customer cancelled is released", ctx do
      {:ok, _} = Delivest.Oms.Orders.cancel_by_client(ctx.order.session_id, nil, ctx.order.id)
      drain()
      refute_received {:remote, _, _, _, _}

      remote_api(self(), ctx.id, "waiting_for_capture")
      assert {:ok, _} = Delivest.Payments.Online.sync(ctx.id)

      assert_received {:remote, "POST", path, _headers, _raw}
      assert String.ends_with?(path, "/cancel")
    end

    test "a late capture of a cancelled order is recorded and refunded once", ctx do
      {:ok, _} = Delivest.Oms.Orders.cancel_by_client(ctx.order.session_id, nil, ctx.order.id)
      remote_api(self(), ctx.id, "succeeded")

      assert {:ok, :refunded_paid} = Delivest.Payments.Online.sync(ctx.id)
      assert {:ok, :refunded_paid} = Delivest.Payments.Online.sync(ctx.id)
      drain()

      assert %{status: :cancelled, awaiting_payment: true} = Repo.get!(Order, ctx.order.id)

      assert [%{status: :paid, amount: 300, refunds: [%{amount: 300}]}] =
               Payments.list(ctx.order.id)

      assert Enum.count(Repo.all(Delivest.Payments.Refund)) == 1
      assert_received {:remote, "POST", path, _headers, _body}
      assert String.ends_with?(path, "/refunds")
    end

    test "release discovers a capture after cancellation and refunds it", ctx do
      order = hold(ctx)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

      insert(:staff_branch,
        staff: staff,
        branch: Repo.get!(Delivest.Identity.Branch, order.branch_id)
      )

      remote_api(self(), ctx.id, "succeeded")

      assert {:ok, _} =
               Delivest.Oms.Orders.cancel_order(order, {:staff, staff}, %{
                 "cancel_reason" => "other"
               })

      drain()
      assert %{status: :cancelled} = Repo.get!(Order, order.id)
      assert [%{status: :paid, refunds: [%{amount: 300}]}] = Payments.list(order.id)
    end

    test "a hold that expires cancels the active order", ctx do
      order = hold(ctx)
      remote_api(self(), ctx.id, "canceled")
      assert {:ok, :cancelled} = Delivest.Payments.Online.sync(ctx.id)

      assert %{status: :cancelled, cancel_reason: :not_paid} = Repo.get!(Order, order.id)
    end

    test "the no-call option accepts a paid order and captures it", ctx do
      staff = insert(:staff, role: insert(:role, permissions: ["finance.update"]))
      branch = Repo.get!(Delivest.Identity.Branch, ctx.order.branch_id)
      insert(:staff_branch, staff: staff, branch: branch)

      {:ok, _} =
        Delivest.Identity.update_payments(staff, branch, %{
          "online" => "true",
          "skip_confirmation_call" => "true"
        })

      hold(ctx)
      drain()

      assert %{status: :accepted} = Repo.get!(Order, ctx.order.id)
      assert [%{status: :paid}] = Payments.list(ctx.order.id)
    end
  end

  describe "refunds" do
    setup %{conn: conn, branch: branch, cart_id: cart_id} do
      stub_yookassa(self())
      body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
      order = Repo.get!(Order, body["data"]["id"])
      [payment] = Payments.list(order.id)
      id = payment.external_id

      remote_api(self(), id, "waiting_for_capture")
      {:ok, _} = Delivest.Payments.Online.sync(id)

      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

      insert(:staff_branch,
        staff: staff,
        branch: Repo.get!(Delivest.Identity.Branch, order.branch_id)
      )

      {:ok, _} =
        Delivest.Oms.Orders.advance_order(Repo.get!(Order, order.id), :accepted, {:staff, staff})

      drain()
      assert [%{status: :paid}] = Payments.list(order.id)
      flush_remote()

      %{order: Repo.get!(Order, order.id), payment: hd(Payments.list(order.id)), id: id}
    end

    defp flush_remote do
      receive do
        {:remote, _, _, _, _} -> flush_remote()
      after
        0 -> :ok
      end
    end

    test "a refund is sent once with the refund id as the key and closed by the webhook", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300, %{reason: "order changed"})
      remote_api(self(), ctx.id, "succeeded")
      drain()

      assert_received {:remote, "POST", path, headers, raw}
      assert String.ends_with?(path, "/refunds")
      assert {"idempotence-key", refund.id} in headers
      assert %{"payment_id" => id, "amount" => %{"value" => "3.00"}} = Jason.decode!(raw)
      assert id == ctx.id

      assert [%{refunds: [%{status: :pending, external_id: "refund-1"}]}] =
               Payments.list(ctx.order.id)

      assert {:ok, _} = Delivest.Payments.Online.sync_refund("refund-1")
      assert {:ok, _} = Delivest.Payments.Online.sync_refund("refund-1")
      assert [%{refunds: [%{status: :succeeded}]}] = Payments.list(ctx.order.id)
      assert Payments.balance(ctx.order) == :refunded
    end

    test "a refund cannot exceed what is left of the payment", ctx do
      assert {:ok, _} = Payments.refund(ctx.payment, 200)
      assert {:error, :refund_too_large} = Payments.refund(ctx.payment, 200)
      assert {:ok, _} = Payments.refund(ctx.payment, 100)
    end

    test "a timed-out refund POST resumes with GET after loading from DB", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300)
      Req.Test.stub(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :timeout))

      assert {:error, {:connection_error, _, :timeout}} =
               Delivest.Payments.Online.send_refund(
                 Repo.get!(Delivest.Payments.Refund, refund.id)
                 |> Repo.preload(:payment)
               )

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        assert conn.method == "GET"

        Req.Test.json(conn, %{
          "items" => [
            %{
              "id" => "refund-1",
              "metadata" => %{"refund_id" => refund.id},
              "payment_id" => ctx.id,
              "amount" => %{"value" => "3.00", "currency" => "RUB"},
              "status" => "pending"
            }
          ]
        })
      end)

      reloaded = Repo.get!(Delivest.Payments.Refund, refund.id) |> Repo.preload(:payment)
      assert :ok = Delivest.Payments.Online.send_refund(reloaded)

      assert %{external_id: "refund-1", status: :pending} =
               Repo.get!(Delivest.Payments.Refund, refund.id)
    end

    test "the poller finds a refund webhook that was missed", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300)
      remote_api(self(), ctx.id, "succeeded")
      assert :ok = Delivest.Payments.Online.send_refund(Repo.preload(refund, :payment))

      later = DateTime.add(DateTime.utc_now(), 300, :second)

      assert [{"refund-1", {:ok, %{status: :succeeded}}}] =
               Delivest.Payments.Online.PollWorker.poll_refunds(later)
    end

    test "a bound refund is checked with GET on retry", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300)
      remote_api(self(), ctx.id, "succeeded")
      assert :ok = Delivest.Payments.Online.send_refund(Repo.preload(refund, :payment))
      flush_remote()

      reloaded = Repo.get!(Delivest.Payments.Refund, refund.id) |> Repo.preload(:payment)
      assert :ok = Delivest.Payments.Online.send_refund(reloaded)
      assert_received {:remote, "GET", path, _headers, _body}
      assert String.ends_with?(path, "/refunds/refund-1")
      refute_received {:remote, "POST", _, _, _}
    end

    test "an old unbound refund is reconciled without a new POST", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300)

      from(r in Delivest.Payments.Refund, where: r.id == ^refund.id)
      |> Repo.update_all(set: [inserted_at: DateTime.add(DateTime.utc_now(), -86_401, :second)])

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(self(), {:remote, conn.method, conn.request_path})
        Req.Test.json(conn, %{"items" => []})
      end)

      reloaded = Repo.get!(Delivest.Payments.Refund, refund.id) |> Repo.preload(:payment)
      assert {:error, :refund_outcome_unknown} = Delivest.Payments.Online.send_refund(reloaded)
      assert_received {:remote, "GET", "/v3/refunds"}
      refute_received {:remote, "POST", _}
    end

    test "an old unbound refund is linked by its metadata", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300)

      from(r in Delivest.Payments.Refund, where: r.id == ^refund.id)
      |> Repo.update_all(set: [inserted_at: DateTime.add(DateTime.utc_now(), -86_401, :second)])

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(self(), {:remote, conn.method, conn.request_path})

        Req.Test.json(conn, %{
          "items" => [
            %{
              "id" => "refund-1",
              "status" => "pending",
              "payment_id" => ctx.id,
              "amount" => %{"value" => "3.00", "currency" => "RUB"},
              "metadata" => %{"refund_id" => refund.id}
            }
          ]
        })
      end)

      reloaded = Repo.get!(Delivest.Payments.Refund, refund.id) |> Repo.preload(:payment)
      assert :ok = Delivest.Payments.Online.send_refund(reloaded)
      assert %{external_id: "refund-1"} = Repo.get!(Delivest.Payments.Refund, refund.id)
      assert_received {:remote, "GET", "/v3/refunds"}
      refute_received {:remote, "POST", _}
    end

    test "an unbound refund needs a complete, unambiguous listing under the original shop", ctx do
      {:ok, refund} = Payments.refund(ctx.payment, 300)
      refund = Repo.preload(refund, :payment)

      item = %{
        "id" => "r1",
        "metadata" => %{"refund_id" => refund.id},
        "payment_id" => ctx.id,
        "amount" => %{"value" => "3.00", "currency" => "RUB"},
        "status" => "succeeded"
      }

      for {second, reason} <- [
            {%{"items" => [%{item | "id" => "r2"}]}, :ambiguous},
            {%{"items" => [], "next_cursor" => "again"}, :scan_incomplete}
          ] do
        Req.Test.stub(Delivest.HTTP.Client, fn conn ->
          assert conn.method == "GET"

          page =
            if conn.query_string =~ "cursor=again",
              do: second,
              else: %{"items" => [item], "next_cursor" => "again"}

          Req.Test.json(conn, page)
        end)

        assert {:error, ^reason} = Delivest.Payments.Online.reconcile_refund(refund)

        assert %{status: :pending, external_id: nil, reconciliation_error: error} =
                 Repo.reload!(refund)

        assert error == Atom.to_string(reason)
      end

      settings = Yookassa.get_settings()
      settings |> Ecto.Changeset.change(shop_id: "999999") |> Repo.update!()
      Req.Test.stub(Delivest.HTTP.Client, fn _ -> flunk("wrong shop") end)
      assert {:error, :shop_mismatch} = Delivest.Payments.Online.reconcile_refund(refund)
    end

    test "an authenticated late refund webhook can identify an unbound refund", ctx do
      {:ok, refund} = Payments.refund(ctx.payment, 300)

      item = %{
        "id" => "late",
        "metadata" => %{"refund_id" => refund.id},
        "payment_id" => ctx.id,
        "amount" => %{"value" => "3.00", "currency" => "RUB"},
        "status" => "succeeded"
      }

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        assert conn.method == "GET"

        Req.Test.json(
          conn,
          if(conn.request_path == "/v3/refunds", do: %{"items" => [item]}, else: item)
        )
      end)

      assert :ok =
               Yookassa.Webhook.handle_inbox(%{
                 payload: %{"event" => "refund.succeeded", "object" => %{"id" => "late"}}
               })

      assert %{status: :succeeded, external_id: "late"} = Repo.reload!(refund)
    end

    test "a refund response for another payment is rejected", ctx do
      assert {:ok, refund} = Payments.refund(ctx.payment, 300)

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{
          "id" => "refund-1",
          "status" => "succeeded",
          "payment_id" => "another-payment",
          "amount" => %{"value" => "3.00", "currency" => "RUB"}
        })
      end)

      assert {:error, :payment_mismatch} =
               Delivest.Payments.Online.send_refund(Repo.preload(refund, :payment))

      assert %{status: :pending, external_id: nil} =
               Repo.get!(Delivest.Payments.Refund, refund.id)
    end

    test "lowering the total of a paid order refunds the difference", ctx do
      remote_api(self(), ctx.id, "succeeded", "2.00")
      lowered = %{ctx.order | total_amount: 100}

      assert {:ok, _} = Payments.sync(Repo, lowered)
      drain()

      assert [%{refunds: [%{amount: 200}]}] = Payments.list(ctx.order.id)
      assert_received {:remote, "POST", path, _headers, raw}
      assert String.ends_with?(path, "/refunds")
      assert %{"amount" => %{"value" => "2.00"}} = Jason.decode!(raw)
    end

    test "a fully refunded payment takes no more refunds", ctx do
      [payment] = Payments.list(ctx.order.id)
      {:ok, _} = Payments.refund(payment, 300)
      drain()
      assert {:error, :refund_too_large} = Payments.refund(payment, 1)
    end
  end

  describe "resizing a hold" do
    test "lowering the total of an unpaid hold lowers the sum that is captured", %{
      conn: conn,
      branch: branch,
      cart_id: cart_id
    } do
      stub_yookassa(self())
      body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
      order = Repo.get!(Order, body["data"]["id"])
      [payment] = Payments.list(order.id)
      id = payment.external_id

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{
          "id" => id,
          "status" => "waiting_for_capture",
          "amount" => %{"value" => "3.00", "currency" => "RUB"}
        })
      end)

      {:ok, _} = Delivest.Payments.Online.sync(id)
      assert {:ok, _} = Payments.sync(Repo, %{Repo.get!(Order, order.id) | total_amount: 200})
      assert [%{amount: 200, status: :authorized}] = Payments.list(order.id)

      assert {:ok, _} = Payments.sync(Repo, %{Repo.get!(Order, order.id) | total_amount: 900})
      assert [%{amount: 300}] = Payments.list(order.id)
    end

    test "a confirmed capture above the resized amount is recorded at its actual amount", %{
      conn: conn,
      branch: branch,
      cart_id: cart_id
    } do
      stub_yookassa(self())
      body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
      order = Repo.get!(Order, body["data"]["id"])
      [payment] = Payments.list(order.id)
      id = payment.external_id

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{
          "id" => id,
          "status" => "waiting_for_capture",
          "amount" => %{"value" => "3.00", "currency" => "RUB"}
        })
      end)

      assert {:ok, :authorized} = Delivest.Payments.Online.sync(id)
      assert {:ok, _} = Payments.sync(Repo, %{Repo.get!(Order, order.id) | total_amount: 200})
      assert [%{amount: 200}] = Payments.list(order.id)

      for value <- ["1.00", "4.00"] do
        Req.Test.stub(Delivest.HTTP.Client, fn conn ->
          Req.Test.json(conn, %{
            "id" => id,
            "status" => "succeeded",
            "amount" => %{"value" => value, "currency" => "RUB"}
          })
        end)

        assert {:error, :amount_mismatch} = Delivest.Payments.Online.sync(id)
        assert [%{status: :authorized, amount: 200}] = Payments.list(order.id)
      end

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{
          "id" => id,
          "status" => "succeeded",
          "amount" => %{"value" => "3.00", "currency" => "RUB"}
        })
      end)

      assert {:ok, :paid} = Delivest.Payments.Online.sync(id)
      assert [%{status: :paid, amount: 300}] = Payments.list(order.id)
    end
  end

  describe "abandoned payments and reconciliation" do
    alias Delivest.Integrations.Yookassa.Reconciliation
    alias Delivest.Payments.Online.PollWorker

    setup %{conn: conn, branch: branch, cart_id: cart_id} do
      stub_yookassa(self())
      body = conn |> post(~p"/client/orders", params(branch, cart_id)) |> json_response(200)
      order = Repo.get!(Order, body["data"]["id"])
      [payment] = Payments.list(order.id)
      %{order: order, payment: payment, id: payment.external_id}
    end

    defp remote_body(ctx, status, value \\ "3.00") do
      %{
        "id" => ctx.id,
        "status" => status,
        "amount" => %{"value" => value, "currency" => "RUB"},
        "metadata" => %{"payment_id" => ctx.payment.id}
      }
    end

    test "an unpaid order is cancelled after fifteen minutes", ctx do
      remote_api(self(), ctx.id, "pending")

      assert [] = PollWorker.abandon(DateTime.add(DateTime.utc_now(), 5, :minute))
      refute Repo.get!(Order, ctx.order.id).status == :cancelled

      assert [{_id, {:ok, _}}] = PollWorker.abandon(DateTime.add(DateTime.utc_now(), 16, :minute))
      assert %{status: :cancelled, cancel_reason: :not_paid} = Repo.get!(Order, ctx.order.id)
      assert [%{status: :cancelled}] = Payments.list(ctx.order.id)
    end

    test "the reconciliation finds nothing when both sides agree", ctx do
      assert [] = Reconciliation.run([remote_body(ctx, "pending")])
    end

    test "the reconciliation heals a status the webhook missed", ctx do
      later = DateTime.add(DateTime.utc_now(), 1, :hour)
      assert [] = Reconciliation.run([remote_body(ctx, "waiting_for_capture")], later)
      assert [%{status: :authorized}] = Payments.list(ctx.order.id)
    end

    test "the reconciliation reports a different amount, a missing and an unknown payment", ctx do
      assert [{:amount, id}] = Reconciliation.run([remote_body(ctx, "pending", "9.00")])
      assert id == ctx.id

      assert [{:missing, id}] = Reconciliation.run([])
      assert id == ctx.id

      stranger = %{remote_body(ctx, "pending") | "id" => "other"}
      assert [{:unknown, "other"}] = Reconciliation.run([remote_body(ctx, "pending"), stranger])
    end

    test "the reconciliation warns on the integration health", ctx do
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        Req.Test.json(conn, %{"type" => "list", "items" => [remote_body(ctx, "pending", "9.00")]})
      end)

      assert :done = Reconciliation.poll("all")
      assert %{status: :ok, warning: "reconcile_issues:1"} = Health.get(:yookassa, nil)
    end
  end
end
