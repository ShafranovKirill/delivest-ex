defmodule Delivest.Payments.OnlineFiscalTest do
  # Shares global YooKassa settings and provider health rows with other suites.
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory
  import Ecto.Query

  alias Delivest.Fiscal
  alias Delivest.Fiscal.BranchSettings
  alias Delivest.Fiscal.RefundWorker
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.{BranchInfo, PaymentSettings}
  alias Delivest.Integrations.{AtolOnline, Health, Yookassa}
  alias Delivest.Oms.{Order, Orders}
  alias Delivest.Payments
  alias Delivest.Payments.Online
  alias Delivest.Payments.Refund
  alias Delivest.Repo

  setup %{conn: conn} do
    {:ok, _} = Delivest.Franchise.SettingsStore.save(%{fiscal_enabled: true})
    branch = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      payments: %PaymentSettings{online: true},
      fiscal: %BranchSettings{
        mode: :own,
        inn: "5544332219",
        sno: :usn_income,
        payment_address: "https://v5.online.atol.ru",
        email: "chek@pizza.ru",
        atol: %AtolOnline.Settings{
          login: "login-#{branch.id}",
          password: "secret",
          group_code: "group",
          sandbox: true,
          callback_token: "cb-token"
        }
      }
    })

    Repo.insert!(%Yookassa.Settings{shop_id: "1", secret_key: "k", webhook_token: "t"})

    Repo.insert!(%Health.Status{
      provider: "yookassa",
      status: :ok,
      checked_at: DateTime.utc_now()
    })

    product = insert_branch_product(branch.id, price: 300)
    conn = put_req_header(conn, "x-forwarded-for", "ip-#{System.unique_integer([:positive])}")
    conn = post(conn, ~p"/client/branches/#{branch.id}/select")
    conn = recycle_ip(conn)
    conn = get(conn, ~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]
    conn = post(recycle_ip(conn), ~p"/client/cart/#{cart_id}/items/#{product.id}")
    assert json_response(conn, 200)

    pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(pid, {:call, conn.method, conn.request_path, raw})
      reply(conn)
    end)

    params = %{
      "cart_id" => cart_id,
      "branch_id" => branch.id,
      "fulfillment_type" => "pickup",
      "payment_method" => "online",
      "customer_phone" => build(:client).phone,
      "customer_name" => "Иван"
    }

    body = conn |> recycle_ip() |> post(~p"/client/orders", params) |> json_response(200)
    order = Repo.get!(Order, body["data"]["id"])
    [payment] = Payments.list(order.id)
    {:ok, _} = Online.sync(payment.external_id)

    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: Repo.get!(Branch, branch.id))

    %{order: order, payment: payment, staff: staff}
  end

  defp recycle_ip(conn) do
    ip = get_req_header(conn, "x-forwarded-for")
    conn |> recycle() |> put_req_header("x-forwarded-for", Enum.join(ip, ","))
  end

  defp reply(conn) do
    path = conn.request_path

    cond do
      String.ends_with?(path, "getToken") ->
        Req.Test.json(conn, %{"token" => "tok"})

      String.contains?(path, "/sell") ->
        Req.Test.json(conn, %{
          "uuid" => "u-#{System.unique_integer([:positive])}",
          "status" => "done"
        })

      String.ends_with?(path, "/v3/payments") ->
        Req.Test.json(conn, %{
          "id" => "pay-1",
          "status" => "pending",
          "confirmation" => %{"confirmation_url" => "https://pay.example/1"}
        })

      String.ends_with?(path, "/refunds") ->
        Req.Test.json(conn, %{
          "id" => "refund-1",
          "payment_id" => "pay-1",
          "status" => "pending",
          "amount" => rub("3.00")
        })

      String.contains?(path, "/refunds/") ->
        Req.Test.json(conn, %{
          "id" => "refund-1",
          "payment_id" => "pay-1",
          "status" => "succeeded",
          "amount" => rub("3.00")
        })

      true ->
        status =
          if String.ends_with?(path, "/capture"), do: "succeeded", else: "waiting_for_capture"

        id = path |> String.split("/") |> Enum.find(&String.contains?(&1, "-")) || "pay"
        Req.Test.json(conn, %{"id" => id, "status" => status, "amount" => rub("3.00")})
    end
  end

  defp rub(value), do: %{"value" => value, "currency" => "RUB"}

  defp drain do
    for _round <- 1..3 do
      Oban.drain_queue(queue: :default, with_safety: false, with_recursion: true)
      Delivest.DataCase.deliver_events()
      Oban.drain_queue(queue: :payments, with_safety: false, with_recursion: true)
      Delivest.DataCase.deliver_events()
      Oban.drain_queue(queue: :fiscal, with_safety: false, with_recursion: true)
    end
  end

  defp sell_bodies do
    receive do
      {:call, "POST", path, raw} ->
        if String.contains?(path, "/sell"),
          do: [Jason.decode!(raw) | sell_bodies()],
          else: sell_bodies()

      {:call, _method, _path, _raw} ->
        sell_bodies()
    after
      0 -> []
    end
  end

  defp accept(ctx),
    do: Orders.advance_order(Repo.get!(Order, ctx.order.id), :accepted, {:staff, ctx.staff})

  test "the capture prints the prepayment receipt", ctx do
    {:ok, _} = accept(ctx)
    drain()

    assert [%{kind: :sell, stage: :full_prepayment, status: :done, amount: 300}] =
             Fiscal.list(ctx.order.id)

    assert [%{fiscalized_by: :us}] = Payments.list(ctx.order.id)

    assert [%{"receipt" => receipt}] = sell_bodies()
    assert [%{"payment_method" => "full_prepayment"}] = receipt["items"]
    assert [%{"type" => 1, "sum" => 3}] = receipt["payments"]
  end

  test "scheduled event deliveries still print the prepayment receipt", ctx do
    {:ok, _} = accept(ctx)
    event_ids = Delivest.Events.list("order", ctx.order.id) |> Enum.map(& &1.id)

    {scheduled_count, _} =
      Repo.update_all(
        from(j in Oban.Job,
          where:
            j.queue == "events" and j.state == "available" and
              fragment("?->>'subscriber' = 'fiscal'", j.args),
          where: fragment("?->>'event_id'", j.args) in ^event_ids
        ),
        set: [state: "scheduled", scheduled_at: DateTime.add(DateTime.utc_now(), 60, :second)]
      )

    assert scheduled_count > 0

    drain()

    assert [%{kind: :sell, stage: :full_prepayment, status: :done, amount: 300}] =
             Fiscal.list(ctx.order.id)
  end

  defp capture_before_receipt(ctx) do
    {:ok, _} = accept(ctx)
    Delivest.DataCase.deliver_events()
    Oban.drain_queue(queue: :payments, with_safety: false)
    Delivest.DataCase.deliver_events()
    assert [prepayment = %{stage: :full_prepayment, status: :pending}] = Fiscal.list(ctx.order.id)
    prepayment
  end

  test "completing the order prints the final receipt that offsets the prepayment", ctx do
    prepayment = capture_before_receipt(ctx)
    {:ok, _} = Orders.advance_order(Repo.get!(Order, ctx.order.id), :completed, :system)

    event =
      Enum.find(
        Delivest.Events.list("order", ctx.order.id),
        &match?(%{type: "order.status_changed", payload: %{"to" => "completed"}}, &1)
      )

    assert event
    assert {:error, :prepayment_receipt_pending} = Fiscal.OrderSubscriber.handle(event)
    assert {:ok, %{status: :done}} = Fiscal.register(prepayment)
    _ = sell_bodies()
    drain()

    assert [%{stage: :full_prepayment}, final = %{kind: :sell, stage: :full_payment, amount: 300}] =
             Fiscal.list(ctx.order.id)

    assert [%{"receipt" => receipt}] = sell_bodies()
    assert [%{"payment_method" => "full_payment"}] = receipt["items"]
    assert [%{"type" => 2, "sum" => 3}] = receipt["payments"]

    [payment] = Payments.list(ctx.order.id)
    {:ok, refund} = Payments.refund(payment, 300)
    drain()
    assert {:ok, _} = Online.sync_refund("refund-1")
    drain()

    assert Enum.any?(Fiscal.list(ctx.order.id), fn receipt ->
             receipt.refund_of_id == final.id and receipt.payment_refund_id == refund.id
           end)
  end

  test "after a lost refund response the poller recovers once and late webhooks are harmless",
       ctx do
    sale = capture_before_receipt(ctx)
    assert {:ok, _} = Fiscal.register(sale)
    [payment] = Payments.list(ctx.order.id)
    {:ok, refund} = Payments.refund(payment, 300)

    remote = %{
      "id" => "recovered",
      "payment_id" => payment.external_id,
      "metadata" => %{"refund_id" => refund.id},
      "status" => "succeeded",
      "amount" => rub("3.00")
    }

    job =
      Repo.one!(from j in Oban.Job, where: fragment("?->>'refund_id' = ?", j.args, ^refund.id))

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.request_path == "/v3/refunds"
      send(self(), {:refund_call, conn.method})

      if conn.method == "POST",
        do: Req.Test.transport_error(conn, :timeout),
        else: Req.Test.json(conn, %{"items" => []})
    end)

    assert {:error, _} = Online.RefundWorker.perform(%{job | attempt: 1})
    assert_received {:refund_call, "POST"}

    for attempt <- 2..10 do
      assert {:error, :refund_outcome_unknown} =
               Online.RefundWorker.perform(%{job | attempt: attempt})

      assert_received {:refund_call, "GET"}
    end

    refute_received {:refund_call, "POST"}
    assert Payments.refund_left(payment) == 0

    assert %{status: :pending, external_id: nil, reconciliation_error: "refund_outcome_unknown"} =
             Repo.reload!(refund)

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      case {conn.method, conn.request_path} do
        {"POST", "/v3/refunds"} -> flunk("refund was already requested")
        {"GET", "/v3/refunds"} -> Req.Test.json(conn, %{"items" => [remote]})
        {"GET", "/v3/refunds/recovered"} -> Req.Test.json(conn, remote)
        _ -> reply(conn)
      end
    end)

    later = DateTime.add(DateTime.utc_now(), 300)
    assert [] = Online.PollWorker.poll_refunds(later)
    job |> Ecto.Changeset.change(state: "discarded", attempt: 10) |> Repo.update!()
    assert [{_, {:ok, %{status: :succeeded}}}] = Online.PollWorker.poll_refunds(later)

    for _ <- 1..2 do
      assert :ok =
               Yookassa.Webhook.handle_inbox(%{
                 payload: %{"event" => "refund.succeeded", "object" => %{"id" => "recovered"}}
               })
    end

    drain()
    assert [%{kind: :sell}, %{kind: :sell_refund, status: :done}] = Fiscal.list(ctx.order.id)

    assert [%{status: :succeeded, external_id: "recovered", reconciliation_error: nil}] =
             Repo.all(Refund)
  end

  test "a refund prints a refund receipt", ctx do
    sale = capture_before_receipt(ctx)

    [payment] = Payments.list(ctx.order.id)
    {:ok, refund} = Payments.refund(payment, 300)
    Oban.drain_queue(queue: :default, with_safety: false)
    assert {:ok, _} = Online.sync_refund("refund-1")
    assert {:ok, _} = Online.sync_refund("refund-1")
    refund_job = %Oban.Job{args: %{"refund_id" => refund.id}}
    assert {:snooze, 300} = RefundWorker.perform(refund_job)
    assert [_sale] = Fiscal.list(ctx.order.id)
    assert {:ok, sale} = Fiscal.register(sale)
    assert {:error, :refund_online_payment} = Fiscal.refund(sale, ctx.staff)
    _ = sell_bodies()
    drain()

    assert :ok = RefundWorker.perform(refund_job)

    assert [_prepayment, %{kind: :sell_refund, stage: :full_prepayment, amount: 300} = receipt] =
             Fiscal.list(ctx.order.id)

    assert receipt.payment_refund_id == refund.id
    assert [%{"external_id" => external_id}] = sell_bodies()
    assert external_id == receipt.id
  end

  test "cancelling a captured order refunds it", ctx do
    {:ok, _} = accept(ctx)
    drain()

    {:ok, _} =
      Orders.cancel_order(Repo.get!(Order, ctx.order.id), {:staff, ctx.staff}, %{
        "cancel_reason" => "other"
      })

    drain()

    assert [%{refunds: [%{amount: 300}]}] = Payments.list(ctx.order.id)
  end

  test "separate confirmed partial refunds have separate receipts", ctx do
    sale = capture_before_receipt(ctx)
    assert {:ok, %{status: :done}} = Fiscal.register(sale)
    [payment] = Payments.list(ctx.order.id)

    for amount <- [100, 200] do
      assert {:ok, refund} = Payments.refund(payment, amount)
      refund |> Refund.move_changeset(:succeeded) |> Repo.update!()

      assert {:ok, receipt} = Fiscal.issue_online_refund(refund.id)
      assert receipt.amount == amount
      assert receipt.payment_refund_id == refund.id
      assert {:ok, nil} = Fiscal.issue_online_refund(refund.id)
    end

    assert Fiscal.list(ctx.order.id)
           |> Enum.filter(&(&1.kind == :sell_refund))
           |> Enum.map(& &1.amount)
           |> Enum.sort() == [100, 200]
  end
end
