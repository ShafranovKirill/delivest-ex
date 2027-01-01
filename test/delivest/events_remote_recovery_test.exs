defmodule Delivest.EventsRemoteRecoveryTest do
  use Delivest.DataCase, async: false
  use Oban.Testing, repo: Delivest.Repo

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Couriers.Delivery, as: CourierDelivery
  alias Delivest.Events.{DeliverWorker, Delivery, Event}
  alias Delivest.Fiscal.{BranchSettings, Receipt, RegisterWorker}
  alias Delivest.Franchise.SettingsStore
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.AtolOnline
  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.YandexDelivery.{ClaimLookupWorker, ClaimRequestWorker, Settings}
  alias Delivest.Oms.Order
  alias Delivest.Payments
  alias Delivest.Payments.{CaptureAttempt, Online, Payment}

  test "Yandex courier remote success survives a worker kill before delivery commit" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn -> courier_recovery_case() end)
  end

  defp courier_recovery_case do
    suffix = System.unique_integer([:positive])

    branch =
      insert(:branch,
        name: "Центральный #{suffix}",
        slug: "s3-courier-#{suffix}",
        code: "S3#{suffix}"
      )

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      city: "Тюмень",
      address: "ул Ленина, 1",
      latitude: 57.15,
      longitude: 65.53,
      phone_number: "+73452000000",
      couriers: %{source: :yandex, search: :preparing},
      yandex_delivery: %Settings{token: "local-test-token", contact_email: "kitchen@example.com"}
    })

    phone =
      "+7" <> String.pad_leading(Integer.to_string(System.unique_integer([:positive])), 10, "0")

    client = insert(:client, phone: phone, name: "Анна")

    order =
      branch.id
      |> order_fixture(price: 30_000, quantity: 2)
      |> Ecto.Changeset.change(
        fulfillment_type: :delivery,
        status: :preparing,
        client_id: client.id,
        customer_phone: client.phone,
        customer_name: client.name,
        total_amount: 60_000,
        address: %Order.Address{
          city: "Тюмень",
          street: "ул Республики",
          house: "10",
          latitude: 57.1,
          longitude: 65.5
        }
      )
      |> Repo.update!()

    clear_prior_events(order.id)

    event =
      Repo.insert!(%Event{
        type: "order.status_changed",
        aggregate_type: "order",
        aggregate_id: order.id,
        sequence: next_sequence(order),
        branch_id: branch.id,
        payload: %{"to" => "preparing"}
      })

    {:ok, job} = Oban.insert(DeliverWorker.new(%{event_id: event.id, subscriber: "couriers"}))
    job = Repo.reload!(job)

    product_id =
      order |> Repo.preload(:items) |> Map.fetch!(:items) |> hd() |> Map.fetch!(:product_id)

    calls = start_supervised!({Agent, fn -> [] end})

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      cond do
        String.ends_with?(conn.request_path, "/claims/create") ->
          request_id = Plug.Conn.fetch_query_params(conn).query_params["request_id"]
          claim = %{"id" => "claim-#{request_id}", "status" => "new", "version" => 1}
          Agent.update(calls, &[{:create, request_id, claim} | &1])
          Req.Test.json(conn, claim)

        String.ends_with?(conn.request_path, "/claims/search") ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          %{"external_order_id" => number} = Jason.decode!(body)

          claims =
            Agent.get_and_update(calls, fn history ->
              claims = for {:create, _request_id, claim} <- history, do: claim
              {claims, [{:search, number} | history]}
            end)

          Req.Test.json(conn, %{"claims" => claims})
      end
    end)

    parent = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          Process.put(:s3_barrier, true)

          receive do
            {:go, request_job} -> ClaimRequestWorker.perform(%{request_job | attempt: 1})
          end
        end)
      end)

    handler = "s3-courier-kill-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        fn _, _, metadata, _ ->
          if Process.get(:s3_barrier) == true and
               String.contains?(metadata.query || "", "UPDATE \"deliveries\"") and
               String.contains?(metadata.query || "", "\"external_id\" =") do
            send(parent, {:before_commit, self()})

            receive do
              :release -> :ok
            end
          end
        end,
        nil
      )

    try do
      :ok = Req.Test.allow(Delivest.HTTP.Client, self(), pid)
      assert :ok = DeliverWorker.perform(%{job | attempt: 1})
      assert %CourierDelivery{external_id: nil} = Repo.get!(CourierDelivery, event.id)
      assert [] = Agent.get(calls, & &1)

      assert [request_job] =
               all_enqueued(worker: ClaimRequestWorker, args: %{delivery_id: event.id})

      send(pid, {:go, request_job})
      assert_receive {:before_commit, ^pid}, 5_000
      assert [{:create, request_id, _claim}] = Agent.get(calls, & &1)
      assert request_id == event.id
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
      :telemetry.detach(handler)

      assert %CourierDelivery{external_id: nil} = Repo.get!(CourierDelivery, event.id)
      assert {:ok, _job} = ClaimRequestWorker.perform(%{request_job | attempt: 2})

      assert [lookup_job] =
               all_enqueued(worker: ClaimLookupWorker, args: %{delivery_id: event.id})

      assert :ok = ClaimLookupWorker.perform(lookup_job)

      assert %CourierDelivery{id: id, external_id: external_id} =
               Repo.get_by(CourierDelivery, order_id: order.id)

      assert id == event.id
      assert external_id == "claim-#{event.id}"
      assert [{:search, number}, {:create, ^request_id, _claim}] = Agent.get(calls, & &1)
      assert number == order.number
    after
      Process.exit(pid, :kill)
      :telemetry.detach(handler)
      cleanup_courier_fixture(job, order, product_id, client, branch)
    end
  end

  defp cleanup_courier_fixture(job, order, product_id, client, branch) do
    Repo.query!("DELETE FROM oban_jobs WHERE id = $1", [job.id])

    Repo.query!(
      "DELETE FROM integration_requests WHERE branch_id::text = $1 OR order_id::text = $2",
      [branch.id, order.id]
    )

    cleanup_scoped_background(order, branch)
    Repo.query!("DELETE FROM domain_events WHERE aggregate_id::text = $1", [order.id])
    Repo.delete!(order)
    if order.cart_id, do: Repo.query!("DELETE FROM carts WHERE id::text = $1", [order.cart_id])

    Repo.query!("DELETE FROM entity_relations WHERE from_id::text = $1 OR to_id::text = $2", [
      branch.id,
      product_id
    ])

    Repo.query!("DELETE FROM products WHERE id::text = $1", [product_id])
    Repo.query!("DELETE FROM clients WHERE id::text = $1", [client.id])
    Repo.query!("DELETE FROM branch_info WHERE branch_id::text = $1", [branch.id])
    Repo.delete!(branch)
  end

  test "ATOL success before a killed worker is confirmed by callback without another POST" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn -> fiscal_recovery_case() end)
  end

  defp fiscal_recovery_case do
    suffix = System.unique_integer([:positive])

    branch =
      insert(:branch,
        name: "S3 fiscal #{suffix}",
        slug: "s3-fiscal-#{suffix}",
        code: "F3#{suffix}"
      )

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      fiscal: %BranchSettings{
        mode: :own,
        inn: "5544332219",
        sno: :usn_income,
        payment_address: "https://v5.online.atol.ru",
        email: "chek@pizza.ru",
        atol: %AtolOnline.Settings{
          login: "s3-#{suffix}",
          password: "secret",
          group_code: "group",
          sandbox: true,
          callback_token: "cb-token"
        }
      }
    })

    order =
      branch.id
      |> order_fixture(price: 59_000)
      |> Ecto.Changeset.change(status: :completed)
      |> Repo.update!()

    product_id =
      order |> Repo.preload(:items) |> Map.fetch!(:items) |> hd() |> Map.fetch!(:product_id)

    original_fiscal_enabled = SettingsStore.get_uncached().fiscal_enabled

    try do
      {:ok, _} = SettingsStore.save(%{fiscal_enabled: true})
      fiscal_recovery_assertions(order, branch, suffix)
    after
      try do
        cleanup_fiscal_fixture(order, product_id, branch)
      after
        {:ok, _} = SettingsStore.save(%{fiscal_enabled: original_fiscal_enabled})
      end
    end
  end

  defp fiscal_recovery_assertions(order, branch, suffix) do
    [payment] = Payments.list(order.id)
    payment |> Ecto.Changeset.change(status: :paid) |> Repo.update!()
    clear_prior_events(order.id)

    event =
      Repo.insert!(%Event{
        type: "order.status_changed",
        aggregate_type: "order",
        aggregate_id: order.id,
        sequence: next_sequence(order),
        branch_id: branch.id,
        payload: %{"to" => "completed"}
      })

    {:ok, delivery_job} =
      Oban.insert(DeliverWorker.new(%{event_id: event.id, subscriber: "fiscal"}))

    delivery_job = Repo.reload!(delivery_job)
    kill_delivery_before_commit(delivery_job)
    assert Repo.all(Ecto.Query.from(r in Receipt, where: r.order_id == ^order.id)) == []
    await_delivery_lock(delivery_job)
    assert :ok = DeliverWorker.perform(%{delivery_job | attempt: 2})

    assert [%Receipt{status: :pending} = receipt] =
             Repo.all(Ecto.Query.from(r in Receipt, where: r.order_id == ^order.id))

    parent = self()
    calls = start_supervised!({Agent, fn -> [] end})

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      if String.ends_with?(conn.request_path, "getToken") do
        Req.Test.json(conn, %{"token" => "tok"})
      else
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        external_id = Jason.decode!(raw)["external_id"]
        previous = Agent.get_and_update(calls, fn ids -> {length(ids), [external_id | ids]} end)

        if previous == 0 do
          send(parent, {:atol_accepted, self(), external_id})

          receive do
            :release -> :ok
          end

          Req.Test.json(conn, %{"uuid" => "u-#{suffix}", "status" => "wait"})
        else
          conn
          |> Plug.Conn.put_status(400)
          |> Req.Test.json(%{
            "uuid" => "u-#{suffix}",
            "error" => %{"code" => 33, "text" => "exists", "type" => "system"}
          })
        end
      end
    end)

    {pid, monitor} =
      spawn_monitor(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          receive do
            :go ->
              RegisterWorker.perform(%Oban.Job{
                args: %{"receipt_id" => receipt.id},
                attempt: 1,
                max_attempts: 8
              })
          end
        end)
      end)

    try do
      :ok = Req.Test.allow(Delivest.HTTP.Client, self(), pid)
      send(pid, :go)
      assert_receive {:atol_accepted, ^pid, external_id}, 5_000
      assert external_id == receipt.id
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
      assert %Receipt{status: :wait} = Repo.get!(Receipt, receipt.id)

      assert :ok =
               RegisterWorker.perform(%Oban.Job{
                 args: %{"receipt_id" => receipt.id},
                 attempt: 2,
                 max_attempts: 8
               })

      assert {:ok, %Receipt{status: :done, uuid: uuid}} =
               Delivest.Fiscal.handle_callback(:atol, "cb-token", %{
                 "uuid" => "u-#{suffix}",
                 "status" => "done",
                 "external_id" => receipt.id
               })

      assert uuid == "u-#{suffix}"
      assert Agent.get(calls, &Enum.reverse/1) == [receipt.id]

      assert [%Receipt{}] =
               Repo.all(Ecto.Query.from(r in Receipt, where: r.order_id == ^order.id))
    after
      Process.exit(pid, :kill)
    end
  end

  defp cleanup_fiscal_fixture(order, product_id, branch) do
    Repo.query!(
      """
      DELETE FROM integration_requests WHERE provider = 'atol'
        AND request::jsonb->>'external_id' IN
          (SELECT COALESCE(external_id, id::text) FROM fiscal_receipts WHERE order_id::text = $1)
      """,
      [order.id]
    )

    Repo.query!(
      "DELETE FROM oban_jobs WHERE args->>'receipt_id' IN (SELECT id::text FROM fiscal_receipts WHERE order_id::text = $1)",
      [order.id]
    )

    Repo.query!("DELETE FROM fiscal_receipts WHERE order_id::text = $1", [order.id])
    cleanup_scoped_background(order, branch)
    Repo.query!("DELETE FROM domain_events WHERE aggregate_id::text = $1", [order.id])
    Repo.delete!(order)
    if order.cart_id, do: Repo.query!("DELETE FROM carts WHERE id::text = $1", [order.cart_id])

    Repo.query!("DELETE FROM entity_relations WHERE from_id::text = $1 OR to_id::text = $2", [
      branch.id,
      product_id
    ])

    Repo.query!("DELETE FROM products WHERE id::text = $1", [product_id])
    Repo.query!("DELETE FROM branch_info WHERE branch_id::text = $1", [branch.id])
    Repo.delete!(branch)
  end

  defp cleanup_scoped_background(order, branch) do
    Repo.query!(
      """
      DELETE FROM oban_jobs WHERE args->>'branch_id' = $1 OR args->>'target' = $1
        OR args->>'order_id' = $2
        OR args->>'event_id' IN (SELECT id::text FROM domain_events WHERE aggregate_id::text = $2)
        OR args->>'id' IN (SELECT id::text FROM domain_events WHERE aggregate_id::text = $2)
        OR args->>'delivery_id' IN (SELECT id::text FROM deliveries WHERE order_id::text = $2)
      """,
      [branch.id, order.id]
    )

    Repo.query!("DELETE FROM audit_events WHERE branch_id::text = $1 OR subject_id::text = $2", [
      branch.id,
      order.id
    ])

    Repo.query!("DELETE FROM order_counters WHERE branch_id::text = $1", [branch.id])
  end

  defp clear_prior_events(order_id) do
    Repo.query!(
      "DELETE FROM oban_jobs WHERE args->>'event_id' IN (SELECT id::text FROM domain_events WHERE aggregate_id::text = $1)",
      [order_id]
    )

    Repo.query!("DELETE FROM domain_events WHERE aggregate_id::text = $1", [order_id])
  end

  defp kill_delivery_before_commit(job) do
    parent = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          Process.put(:s3_delivery_barrier, true)

          receive do
            :go -> DeliverWorker.perform(%{job | attempt: 1})
          end
        end)
      end)

    handler = "s3-delivery-kill-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        fn _, _, metadata, _ ->
          if Process.get(:s3_delivery_barrier) == true and
               String.contains?(metadata.query || "", "UPDATE \"event_deliveries\"") do
            send(parent, {:delivery_before_commit, self()})

            receive do
              :release -> :ok
            end
          end
        end,
        nil
      )

    try do
      send(pid, :go)
      assert_receive {:delivery_before_commit, ^pid}, 5_000
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
    after
      Process.exit(pid, :kill)
      :telemetry.detach(handler)
    end
  end

  test "YooKassa capture verifies remote success after a local worker kill" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn -> payment_recovery_case() end)
  end

  test "YooKassa capture resumes a committed claim after the worker stops before HTTP" do
    with_capture_fixture(fn %{event: event, job: job, payment: payment} ->
      parent = self()

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(
          parent,
          {:capture_http, conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")}
        )

        status = if conn.method == "GET", do: "waiting_for_capture", else: "succeeded"
        Req.Test.json(conn, capture_response(payment, status))
      end)

      stop_capture_before_http(job)
      refute_received {:capture_http, _, _}
      assert %Delivery{status: "pending"} = payment_delivery(event)

      assert %CaptureAttempt{event_id: event_id, claim_token: token} =
               Repo.get!(CaptureAttempt, payment.id)

      assert event_id == event.id and is_binary(token)
      expire_capture_claim(payment)
      assert :ok = DeliverWorker.perform(%{job | attempt: 2})
      assert_received {:capture_http, "GET", []}
      assert_received {:capture_http, "POST", [key]}
      assert key == "#{payment.id}:capture"
      assert %Payment{status: :paid} = Repo.reload!(payment)
    end)
  end

  test "a recovered capture preserves an authorized hold when the order awaits re-acceptance" do
    with_capture_fixture(fn fixture ->
      %{event: event, job: job, next_job: next_job, order: order, payment: payment} = fixture

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(
          self(),
          {:capture_http, conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")}
        )

        status = if conn.method == "GET", do: "waiting_for_capture", else: "succeeded"
        Req.Test.json(conn, capture_response(payment, status))
      end)

      stop_capture_before_http(job)
      refute_received {:capture_http, _, _}
      created = order |> Ecto.Changeset.change(status: :created) |> Repo.update!()
      original = Repo.get!(CaptureAttempt, payment.id)
      expire_capture_claim(payment)

      assert :ok = DeliverWorker.perform(%{job | attempt: 2})
      assert_received {:capture_http, "GET", []}
      refute_received {:capture_http, "POST", _}
      assert %Delivery{status: "delivered"} = payment_delivery(event)
      assert %Payment{status: :authorized} = Repo.reload!(payment)

      assert %CaptureAttempt{event_id: nil, claim_token: nil, lease_until: nil, finished_at: nil} =
               deferred = Repo.reload!(original)

      assert deferred.idempotency_key == original.idempotency_key
      assert deferred.amount == original.amount
      assert :ok = DeliverWorker.perform(next_job)

      accepted = created |> Ecto.Changeset.change(status: :accepted) |> Repo.update!()
      reaccept_event = capture_event(accepted, "accepted")
      assert :ok = reaccept_event |> capture_job() |> DeliverWorker.perform()
      assert_received {:capture_http, "GET", []}
      assert_received {:capture_http, "POST", [key]}
      assert key == original.idempotency_key
      assert %Payment{status: :paid} = Repo.reload!(payment)
      assert %Delivery{status: "delivered"} = payment_delivery(reaccept_event)
    end)
  end

  test "YooKassa capture verifies a successful payment after the provider response is lost" do
    with_capture_fixture(fn %{event: event, job: job, next_job: next_job, payment: payment} ->
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.checked_out?()

        send(
          self(),
          {:capture_http, conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")}
        )

        case conn.method do
          "POST" -> Req.Test.transport_error(conn, :timeout)
          "GET" -> Req.Test.json(conn, capture_response(payment, "succeeded"))
        end
      end)

      assert :ok = DeliverWorker.perform(job)
      assert_received {:capture_http, "POST", [key]}
      assert key == "#{payment.id}:capture"
      assert_received {:capture_http, "GET", []}
      assert %Payment{status: :paid} = Repo.reload!(payment)
      assert %Delivery{status: "delivered"} = payment_delivery(event)
      assert :ok = DeliverWorker.perform(next_job)
      refute_received {:capture_http, _, _}
    end)
  end

  test "a replaced capture claim cannot apply the old worker's response" do
    with_capture_fixture(fn %{event: event, job: job, payment: payment} ->
      parent = self()

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(parent, {:capture_http, self(), Plug.Conn.get_req_header(conn, "idempotence-key")})

        receive do: (:provider_success ->
                       Req.Test.json(conn, capture_response(payment, "succeeded")))
      end)

      {first_pid, first_monitor} = spawn_capture_worker(job)
      {next_pid, next_monitor} = spawn_capture_worker(%{job | attempt: 2})

      try do
        send(first_pid, :go)
        assert_receive {:capture_http, ^first_pid, [_key]}, 5_000
        first_claim = Repo.get!(CaptureAttempt, payment.id)
        expire_capture_claim(payment)

        send(next_pid, :go)
        assert_receive {:capture_http, ^next_pid, []}, 5_000
        next_claim = Repo.get!(CaptureAttempt, payment.id)
        assert first_claim.claim_token != next_claim.claim_token

        send(first_pid, :provider_success)
        assert_receive {:capture_worker_result, ^first_pid, {:snooze, 5}}, 5_000
        assert_receive {:DOWN, ^first_monitor, :process, ^first_pid, :normal}, 5_000
        assert %Payment{status: :authorized} = Repo.reload!(payment)
        assert %Delivery{status: "pending"} = payment_delivery(event)
        assert Repo.reload!(next_claim).claim_token == next_claim.claim_token

        send(next_pid, :provider_success)
        assert_receive {:capture_worker_result, ^next_pid, :ok}, 5_000
        assert_receive {:DOWN, ^next_monitor, :process, ^next_pid, :normal}, 5_000
        assert %Payment{status: :paid} = Repo.reload!(payment)
        assert %Delivery{status: "delivered"} = payment_delivery(event)
      after
        Process.exit(first_pid, :kill)
        Process.exit(next_pid, :kill)
      end
    end)
  end

  test "YooKassa capture rejects a changed amount under an existing idempotency key" do
    with_capture_fixture(fn %{event: event, job: job, next_job: next_job, payment: payment} ->
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(self(), {:capture_http, conn.method})

        case conn.method do
          "POST" -> Req.Test.transport_error(conn, :timeout)
          "GET" -> Req.Test.json(conn, capture_response(payment, "waiting_for_capture"))
        end
      end)

      assert {:error, {:connection_error, _, _}} = DeliverWorker.perform(job)
      assert_received {:capture_http, "POST"}
      assert_received {:capture_http, "GET"}

      Repo.update!(Payment.resize_changeset(payment, payment.amount + 100))

      assert {:error, :capture_request_conflict} = DeliverWorker.perform(%{job | attempt: 2})
      assert_received {:capture_http, "GET"}
      refute_received {:capture_http, "POST"}

      assert %CaptureAttempt{amount: original, finished_at: nil} =
               Repo.get!(CaptureAttempt, payment.id)

      assert original == payment.amount
      assert %Payment{status: :authorized} = Repo.reload!(payment)
      assert %Delivery{status: "pending"} = payment_delivery(event)
      assert {:snooze, 5} = DeliverWorker.perform(next_job)
    end)
  end

  test "a late YooKassa webhook refunds a cancelled order once while its capture is in flight" do
    with_capture_fixture(fn %{job: job, next_job: next_job, order: order, payment: payment} ->
      parent = self()
      remote = capture_response(payment, "succeeded")

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        send(parent, {:capture_http, self(), conn.method})
        receive do: (:provider_success -> Req.Test.json(conn, remote))
      end)

      {pid, monitor} = spawn_capture_worker(job)

      try do
        send(pid, :go)
        assert_receive {:capture_http, ^pid, "POST"}, 5_000

        assert {:ok, %Order{status: :cancelled}} =
                 Delivest.Oms.Orders.cancel_order(order, :system, %{"cancel_reason" => "other"})

        assert {:ok, :refunded_paid} = Online.apply_remote(remote)
        assert {:snooze, 5} = DeliverWorker.perform(next_job)
        send(pid, :provider_success)
        assert_receive {:capture_worker_result, ^pid, :ok}, 5_000
        assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 5_000
        assert :ok = DeliverWorker.perform(next_job)
        assert %Order{status: :cancelled} = Repo.reload!(order)

        assert [%Payment{status: :paid, refunds: [%{amount: refund_amount}]}] =
                 Payments.list(order.id)

        assert refund_amount == payment.amount
        refute_received {:capture_http, _, _}
      after
        Process.exit(pid, :kill)
      end
    end)
  end

  test "cancelled hold is claimed before HTTP and released with one stable key" do
    with_cancel_fixture(fn %{event: event, job: job, next_job: next_job, payment: payment} ->
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()

        assert String.ends_with?(
                 conn.request_path,
                 "/payments/#{payment.external_id}" <>
                   if(conn.method == "POST", do: "/cancel", else: "")
               )

        send(
          self(),
          {:release_http, conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")}
        )

        status = if conn.method == "GET", do: "waiting_for_capture", else: "canceled"
        Req.Test.json(conn, capture_response(payment, status))
      end)

      assert :ok = DeliverWorker.perform(job)
      assert_received {:release_http, "GET", []}
      assert_received {:release_http, "POST", [key]}
      assert key == "#{payment.id}:cancel"
      assert %Payment{status: :cancelled, details: %{"released" => true}} = Repo.reload!(payment)
      assert %Delivery{status: "delivered"} = payment_delivery(event)
      assert :ok = DeliverWorker.perform(next_job)
      refute_received {:release_http, _, _}
    end)
  end

  test "a remote pending hold defers while another cancelled hold is released" do
    with_cancel_fixture(fn %{
                             event: event,
                             job: job,
                             next_event: next_event,
                             next_job: next_job,
                             payment: first
                           } ->
      second =
        %Payment{}
        |> Payment.changeset(%{
          order_id: first.order_id,
          branch_id: first.branch_id,
          method: :online,
          amount: first.amount,
          status: :cancelled,
          provider: "yookassa",
          external_id: "second-#{first.id}"
        })
        |> Repo.insert!()
        |> Ecto.Changeset.change(inserted_at: DateTime.add(first.inserted_at, 1, :second))
        |> Repo.update!()

      calls = start_supervised!({Agent, fn -> [] end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()
        id = conn.request_path |> String.split("/") |> Enum.at(-1)

        id =
          if id == "cancel", do: conn.request_path |> String.split("/") |> Enum.at(-2), else: id

        Agent.update(calls, &[{id, conn.method} | &1])

        status =
          cond do
            id == first.external_id and conn.method == "GET" and
                Agent.get(calls, &Enum.count(&1, fn {item, _} -> item == id end)) == 1 ->
              "pending"

            conn.method == "POST" ->
              "canceled"

            id == first.external_id ->
              "canceled"

            true ->
              "waiting_for_capture"
          end

        Req.Test.json(
          conn,
          capture_response(if(id == first.external_id, do: first, else: second), status)
        )
      end)

      try do
        assert :ok = DeliverWorker.perform(job)
        assert %Payment{details: first_details} = Repo.reload!(first)
        refute first_details["released"]
        assert %Payment{details: %{"released" => true}} = Repo.reload!(second)
        assert %Delivery{status: "delivered"} = payment_delivery(event)
        assert :ok = DeliverWorker.perform(next_job)
        assert %Payment{details: %{"released" => true}} = Repo.reload!(first)
        assert %Delivery{status: "delivered"} = payment_delivery(next_event)

        assert [
                 {first_id, "GET"},
                 {second_id, "GET"},
                 {second_id, "POST"},
                 {first_id, "GET"}
               ] = Agent.get(calls, &Enum.reverse/1)

        assert first_id == first.external_id and second_id == second.external_id
      after
        Repo.query!(
          "DELETE FROM integration_requests WHERE provider = 'yookassa' AND url LIKE $1",
          ["%/payments/#{second.external_id}%"]
        )
      end
    end)
  end

  test "a cancelled hold resumes a committed claim after the worker stops before HTTP" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      parent = self()

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()

        send(
          parent,
          {:release_http, conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")}
        )

        status = if conn.method == "GET", do: "waiting_for_capture", else: "canceled"
        Req.Test.json(conn, capture_response(payment, status))
      end)

      stop_capture_before_http(job)
      refute_received {:release_http, _, _}
      assert %Delivery{status: "pending"} = payment_delivery(event)

      assert %Payment{details: %{"release_intent" => %{"idempotency_key" => key}}} =
               Repo.reload!(payment)

      assert key == "#{payment.id}:cancel"
      expire_release_claim(payment)
      assert :ok = DeliverWorker.perform(%{job | attempt: 2})
      assert_received {:release_http, "GET", []}
      assert_received {:release_http, "POST", [^key]}
      assert %Payment{details: %{"released" => true}} = Repo.reload!(payment)
      assert %Delivery{status: "delivered"} = payment_delivery(event)
    end)
  end

  test "a lost cancel response is resolved by GET without a second POST" do
    with_cancel_fixture(fn %{event: event, job: job, next_job: next_job, payment: payment} ->
      calls = start_supervised!({Agent, fn -> [] end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()

        previous =
          Agent.get_and_update(calls, fn history ->
            {history,
             [{conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")} | history]}
          end)

        case {conn.method, length(previous)} do
          {"GET", 0} -> Req.Test.json(conn, capture_response(payment, "waiting_for_capture"))
          {"POST", 1} -> Req.Test.transport_error(conn, :timeout)
          {"GET", _} -> Req.Test.json(conn, capture_response(payment, "canceled"))
        end
      end)

      assert :ok = DeliverWorker.perform(job)
      assert %Payment{details: %{"released" => true}} = Repo.reload!(payment)
      assert %Delivery{status: "delivered"} = payment_delivery(event)
      assert :ok = DeliverWorker.perform(next_job)

      assert [{"GET", []}, {"POST", [key]}, {"GET", []}] =
               Agent.get(calls, &Enum.reverse/1)

      assert key == "#{payment.id}:cancel"
    end)
  end

  test "an unknown cancel outcome retries by GET and keeps the original key" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      calls = start_supervised!({Agent, fn -> [] end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()

        previous =
          Agent.get_and_update(calls, fn history ->
            {length(history),
             [{conn.method, Plug.Conn.get_req_header(conn, "idempotence-key")} | history]}
          end)

        case {conn.method, previous} do
          {"GET", 0} -> Req.Test.json(conn, capture_response(payment, "waiting_for_capture"))
          {"POST", 1} -> Req.Test.transport_error(conn, :timeout)
          {"GET", 2} -> Req.Test.transport_error(conn, :timeout)
          {"GET", 3} -> Req.Test.json(conn, capture_response(payment, "canceled"))
        end
      end)

      assert {:error, _reason} = DeliverWorker.perform(job)
      assert %Delivery{status: "pending"} = payment_delivery(event)
      assert %Payment{details: %{"release_intent" => intent}} = Repo.reload!(payment)
      assert intent["idempotency_key"] == "#{payment.id}:cancel"
      assert intent["token"] == nil
      assert :ok = DeliverWorker.perform(%{job | attempt: 2})
      assert %Payment{details: %{"released" => true}} = Repo.reload!(payment)

      assert [{"GET", []}, {"POST", [key]}, {"GET", []}, {"GET", []}] =
               Agent.get(calls, &Enum.reverse/1)

      assert key == intent["idempotency_key"]
    end)
  end

  test "a pending response to cancel keeps delivery pending until provider confirms" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      calls = start_supervised!({Agent, fn -> [] end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()

        previous =
          Agent.get_and_update(calls, fn history -> {length(history), [conn.method | history]} end)

        status =
          case {conn.method, previous} do
            {"GET", 0} -> "waiting_for_capture"
            {"POST", 1} -> "pending"
            {"GET", 2} -> "canceled"
          end

        Req.Test.json(conn, capture_response(payment, status))
      end)

      assert {:error, :release_not_confirmed} = DeliverWorker.perform(job)
      assert %Delivery{status: "pending"} = payment_delivery(event)
      assert %Payment{details: details} = Repo.reload!(payment)
      refute details["released"]
      assert :ok = DeliverWorker.perform(%{job | attempt: 2})
      assert %Payment{details: %{"released" => true}} = Repo.reload!(payment)
      assert Agent.get(calls, &Enum.reverse/1) == ["GET", "POST", "GET"]
    end)
  end

  test "a successful cancel is recovered after the worker dies before the local commit" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      parent = self()
      calls = start_supervised!({Agent, fn -> [] end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()

        previous =
          Agent.get_and_update(calls, fn history -> {history, [conn.method | history]} end)

        status = if previous == [], do: "waiting_for_capture", else: "canceled"
        Req.Test.json(conn, capture_response(payment, status))
      end)

      {pid, monitor} = spawn_capture_worker(job)
      handler = "release-after-http-#{payment.id}"

      :ok =
        :telemetry.attach(
          handler,
          [:delivest, :repo, :query],
          fn _, _, metadata, _ ->
            if Process.get(:capture_test_worker) == true and Agent.get(calls, &length/1) == 2 and
                 String.contains?(metadata.query || "", "UPDATE \"order_payments\"") do
              send(parent, {:release_before_commit, self()})
              receive do: (:release -> :ok)
            end
          end,
          nil
        )

      try do
        send(pid, :go)
        assert_receive {:release_before_commit, ^pid}, 5_000
        assert Agent.get(calls, &Enum.reverse/1) == ["GET", "POST"]
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
        assert %Payment{details: details} = Repo.reload!(payment)
        refute details["released"]
        assert %Delivery{status: "pending"} = payment_delivery(event)
        expire_release_claim(payment)
        assert :ok = DeliverWorker.perform(%{job | attempt: 2})
        assert Agent.get(calls, &Enum.reverse/1) == ["GET", "POST", "GET"]
        assert %Payment{details: %{"released" => true}} = Repo.reload!(payment)
      after
        Process.exit(pid, :kill)
        :telemetry.detach(handler)
      end
    end)
  end

  test "a release rejects a response for another provider payment" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()
        send(self(), {:release_http, conn.method})

        Req.Test.json(
          conn,
          capture_response(payment, "canceled") |> Map.put("id", "another-payment")
        )
      end)

      assert {:error, _reason} = DeliverWorker.perform(job)
      assert_received {:release_http, "GET"}
      refute_received {:release_http, "POST"}
      assert %Payment{details: details} = Repo.reload!(payment)
      refute details["released"]
      assert %Delivery{status: "pending"} = payment_delivery(event)
    end)
  end

  test "a release rejects a different provider shop before cancel" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()
        send(self(), {:release_http, conn.method})

        Req.Test.json(
          conn,
          capture_response(payment, "waiting_for_capture")
          |> Map.put("recipient", %{"account_id" => "another-shop"})
        )
      end)

      assert {:error, :shop_mismatch} = DeliverWorker.perform(job)
      assert_received {:release_http, "GET"}
      refute_received {:release_http, "POST"}
      assert %Payment{details: details} = Repo.reload!(payment)
      refute details["released"]
      assert %Delivery{status: "pending"} = payment_delivery(event)
    end)
  end

  test "an expired release claim cannot apply a stale worker response" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      parent = self()

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()
        send(parent, {:release_lookup, self()})

        if self() != parent do
          receive do
            :provider_canceled -> :ok
          end
        end

        Req.Test.json(conn, capture_response(payment, "canceled"))
      end)

      {first_pid, first_monitor} = spawn_capture_worker(job)
      {next_pid, next_monitor} = spawn_capture_worker(%{job | attempt: 2})

      try do
        send(first_pid, :go)
        assert_receive {:release_lookup, ^first_pid}, 5_000
        first_token = Repo.reload!(payment).details["release_intent"]["token"]
        expire_release_claim(payment)

        send(next_pid, :go)
        assert_receive {:release_lookup, ^next_pid}, 5_000
        next_token = Repo.reload!(payment).details["release_intent"]["token"]
        assert first_token != next_token

        send(first_pid, :provider_canceled)
        assert_receive {:capture_worker_result, ^first_pid, {:snooze, 5}}, 5_000
        assert_receive {:DOWN, ^first_monitor, :process, ^first_pid, :normal}, 5_000
        assert %Payment{details: details} = Repo.reload!(payment)
        refute details["released"]
        assert %Delivery{status: "pending"} = payment_delivery(event)

        send(next_pid, :provider_canceled)
        assert_receive {:capture_worker_result, ^next_pid, :ok}, 5_000
        assert_receive {:DOWN, ^next_monitor, :process, ^next_pid, :normal}, 5_000
        assert %Payment{details: %{"released" => true}} = Repo.reload!(payment)
      after
        Process.exit(first_pid, :kill)
        Process.exit(next_pid, :kill)
      end
    end)
  end

  test "two delivery workers and a successful webhook reconcile one late payment" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      parent = self()
      remote = capture_response(payment, "succeeded")
      calls = start_supervised!({Agent, fn -> [] end})

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()
        Agent.update(calls, &[conn.method | &1])
        send(parent, {:release_lookup, self()})

        receive do
          :provider_success -> Req.Test.json(conn, remote)
        end
      end)

      {pid, monitor} = spawn_capture_worker(job)

      try do
        send(pid, :go)
        assert_receive {:release_lookup, ^pid}, 5_000
        assert {:snooze, 5} = DeliverWorker.perform(%{job | attempt: 2})
        assert {:ok, :refunded_paid} = Online.apply_remote(remote)
        send(pid, :provider_success)
        assert_receive {:capture_worker_result, ^pid, :ok}, 5_000
        assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 5_000
        assert :ok = DeliverWorker.perform(%{job | attempt: 3})
        assert %Delivery{status: "delivered"} = payment_delivery(event)

        assert [%Payment{status: :paid, refunds: [%{amount: amount}]}] =
                 Payments.list(payment.order_id)

        assert amount == payment.amount
        assert Agent.get(calls, &Enum.reverse/1) == ["GET"]
      after
        Process.exit(pid, :kill)
      end
    end)
  end

  test "a succeeded provider lookup followed by a webhook refunds only once" do
    with_cancel_fixture(fn %{event: event, job: job, payment: payment} ->
      remote = capture_response(payment, "succeeded")

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        refute Repo.in_transaction?()
        send(self(), {:release_http, conn.method})
        Req.Test.json(conn, remote)
      end)

      assert :ok = DeliverWorker.perform(job)
      assert_received {:release_http, "GET"}
      refute_received {:release_http, "POST"}
      assert %Delivery{status: "delivered"} = payment_delivery(event)
      assert {:ok, _} = Online.apply_remote(remote)

      assert [%Payment{status: :paid, refunds: [%{amount: amount}]}] =
               Payments.list(payment.order_id)

      assert amount == payment.amount
    end)
  end

  defp with_capture_fixture(fun) do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      fixture = capture_fixture()

      try do
        fun.(fixture)
      after
        cleanup_capture_fixture(fixture)
      end
    end)
  end

  defp with_cancel_fixture(fun) do
    with_capture_fixture(fn fixture ->
      %{order: order, payment: payment, event: event, next_event: next_event} = fixture
      order |> Ecto.Changeset.change(status: :cancelled) |> Repo.update!()
      payment |> Ecto.Changeset.change(status: :cancelled) |> Repo.update!()
      event |> Ecto.Changeset.change(payload: %{"to" => "cancelled"}) |> Repo.update!()
      next_event |> Ecto.Changeset.change(payload: %{"to" => "cancelled"}) |> Repo.update!()
      fun.(fixture)
    end)
  end

  defp expire_release_claim(payment) do
    current = Repo.reload!(payment)
    intent = Map.fetch!(current.details, "release_intent")

    current
    |> Payment.link_changeset(current.external_id, %{
      "release_intent" =>
        Map.put(
          intent,
          "lease_until",
          DateTime.utc_now() |> DateTime.add(-1) |> DateTime.to_iso8601()
        )
    })
    |> Repo.update!()
  end

  defp spawn_capture_worker(job) do
    parent = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          Process.put(:capture_test_worker, true)

          receive do
            :go -> send(parent, {:capture_worker_result, self(), DeliverWorker.perform(job)})
          end
        end)
      end)

    :ok = Req.Test.allow(Delivest.HTTP.Client, self(), pid)
    {pid, monitor}
  end

  defp stop_capture_before_http(job) do
    parent = self()
    {pid, monitor} = spawn_capture_worker(job)
    handler = "capture-before-http-#{job.id}"

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        fn _, _, metadata, _ ->
          if Process.get(:capture_test_worker) and metadata.query == "commit" do
            send(parent, {:capture_claim_committed, self()})
            receive do: (:release -> :ok)
          end
        end,
        nil
      )

    try do
      send(pid, :go)
      assert_receive {:capture_claim_committed, ^pid}, 5_000
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
    after
      Process.exit(pid, :kill)
      :telemetry.detach(handler)
    end
  end

  defp capture_fixture do
    suffix = System.unique_integer([:positive])

    branch =
      insert(:branch,
        name: "S3 payment #{suffix}",
        slug: "s3-payment-#{suffix}",
        code: "P3#{suffix}"
      )

    order =
      branch.id
      |> order_fixture(price: 30_000)
      |> Ecto.Changeset.change(status: :accepted)
      |> Repo.update!()

    product_id =
      order |> Repo.preload(:items) |> Map.fetch!(:items) |> hd() |> Map.fetch!(:product_id)

    [payment] = Payments.list(order.id)

    payment =
      payment
      |> Ecto.Changeset.change(
        method: :online,
        status: :authorized,
        provider: "yookassa",
        external_id: "pay-#{suffix}"
      )
      |> Repo.update!()

    settings =
      Repo.insert!(%Yookassa.Settings{
        shop_id: "1",
        secret_key: "local-secret",
        webhook_token: "t"
      })

    clear_prior_events(order.id)

    event = capture_event(order, "accepted")
    next_event = capture_event(order, "preparing")

    %{
      branch: branch,
      order: order,
      product_id: product_id,
      payment: payment,
      settings: settings,
      job: capture_job(event),
      event: event,
      next_job: capture_job(next_event),
      next_event: next_event
    }
  end

  defp capture_event(order, status) do
    event =
      Repo.insert!(%Event{
        type: "order.status_changed",
        aggregate_type: "order",
        aggregate_id: order.id,
        sequence: next_sequence(order),
        branch_id: order.branch_id,
        payload: %{"to" => status}
      })

    Repo.insert!(%Delivery{event_id: event.id, subscriber: "payments"})
    event
  end

  defp capture_job(event) do
    {:ok, job} = Oban.insert(DeliverWorker.new(%{event_id: event.id, subscriber: "payments"}))
    Repo.reload!(job)
  end

  defp payment_recovery_case do
    %{job: job, payment: payment, next_job: next_job} = fixture = capture_fixture()
    gateway = start_supervised!({Agent, fn -> %{keys: [], captured: MapSet.new()} end})
    capture_delay = if System.get_env("DELIVEST_STAGE_ONE_MEASURE") == "1", do: 250, else: 0
    parent = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      key = List.first(Plug.Conn.get_req_header(conn, "idempotence-key"))

      if self() != parent do
        send(parent, {:capture_started, self(), Repo.checked_out?()})
        receive do: (:provider_success -> :ok)
      end

      if self() == parent and capture_delay > 0 do
        {delay_us, checked_out?} =
          :timer.tc(fn ->
            checked_out? = Repo.checked_out?()

            receive do
            after
              capture_delay -> checked_out?
            end
          end)

        send(parent, {:capture_provider_delay, delay_us, checked_out?})
      end

      if conn.method == "POST" do
        Agent.update(gateway, fn state ->
          %{keys: [key | state.keys], captured: MapSet.put(state.captured, key)}
        end)
      else
        assert conn.method == "GET"
        send(parent, :capture_lookup)
      end

      Req.Test.json(conn, capture_response(payment, "succeeded"))
    end)

    {pid, monitor} =
      spawn_monitor(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          Process.put(:s3_payment_barrier, true)

          receive do
            :go -> DeliverWorker.perform(%{job | attempt: 1})
          end
        end)
      end)

    handler = "s3-payment-kill-#{payment.id}"

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        fn _, _, metadata, _ ->
          if Process.get(:s3_payment_barrier) == true and
               String.contains?(metadata.query || "", "UPDATE \"order_payments\"") do
            send(parent, {:payment_before_commit, self()})

            receive do
              :release -> :ok
            end
          end
        end,
        nil
      )

    try do
      :ok = Req.Test.allow(Delivest.HTTP.Client, self(), pid)
      send(pid, :go)
      assert_receive {:capture_started, ^pid, false}, 5_000
      assert {:snooze, 5} = DeliverWorker.perform(job)
      assert {:snooze, 5} = DeliverWorker.perform(next_job)
      assert %Delivery{status: "pending"} = payment_delivery(fixture.event)
      assert %Delivery{status: "pending"} = payment_delivery(fixture.next_event)
      assert %{keys: []} = Agent.get(gateway, & &1)
      send(pid, :provider_success)
      assert_receive {:payment_before_commit, ^pid}, 5_000
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
      :telemetry.detach(handler)
      assert %Payment{status: :authorized} = Repo.reload!(payment)
      await_delivery_lock(job)
      assert {:snooze, 5} = DeliverWorker.perform(%{job | attempt: 2})
      expire_capture_claim(payment)
      {attempt_us, :ok} = :timer.tc(fn -> DeliverWorker.perform(%{job | attempt: 2}) end)

      if capture_delay > 0 do
        assert_received {:capture_provider_delay, delay_us, false}

        metrics = %{
          attempt_us: attempt_us,
          provider_delay_us: delay_us,
          connection_held_during_delay?: false
        }

        IO.puts("stage two capture: #{Jason.encode!(metrics)}")
      end

      assert %Payment{status: :paid} = Repo.reload!(payment)

      assert :ok = DeliverWorker.perform(%{job | attempt: 3})
      assert :ok = DeliverWorker.perform(next_job)
      assert %Delivery{status: "delivered"} = delivery = payment_delivery(fixture.event)
      assert %Delivery{status: "delivered"} = next_delivery = payment_delivery(fixture.next_event)
      assert DateTime.before?(delivery.delivered_at, next_delivery.delivered_at)
      key = "#{payment.id}:capture"
      assert_received :capture_lookup
      assert %{keys: [^key], captured: captured} = Agent.get(gateway, & &1)
      assert captured == MapSet.new([key])
    after
      Process.exit(pid, :kill)
      :telemetry.detach(handler)
      cleanup_capture_fixture(fixture)
    end
  end

  defp payment_delivery(event),
    do: Repo.get_by!(Delivery, event_id: event.id, subscriber: "payments")

  defp expire_capture_claim(payment) do
    Repo.get!(CaptureAttempt, payment.id)
    |> Ecto.Changeset.change(lease_until: DateTime.add(DateTime.utc_now(), -1))
    |> Repo.update!()
  end

  defp capture_response(payment, status) do
    %{value: value, currency: currency} = Yookassa.Api.amount(payment.amount)

    %{
      "id" => payment.external_id,
      "status" => status,
      "amount" => %{"value" => value, "currency" => currency}
    }
  end

  defp cleanup_capture_fixture(fixture) do
    Repo.delete!(fixture.settings)

    Repo.query!(
      "DELETE FROM integration_requests WHERE provider = 'yookassa' AND url LIKE $1",
      ["%/payments/#{fixture.payment.external_id}%"]
    )

    Repo.query!(
      "DELETE FROM oban_jobs WHERE args->>'refund_id' IN (SELECT id::text FROM order_refunds WHERE payment_id::text = $1)",
      [fixture.payment.id]
    )

    cleanup_fiscal_fixture(fixture.order, fixture.product_id, fixture.branch)
  end

  defp next_sequence(order) do
    %{rows: [[sequence]]} =
      Repo.query!(
        """
        INSERT INTO event_sequences (aggregate_type, aggregate_id, value)
        VALUES ('order', $1, 1)
        ON CONFLICT (aggregate_type, aggregate_id)
        DO UPDATE SET value = event_sequences.value + 1
        RETURNING value
        """,
        [Ecto.UUID.dump!(order.id)]
      )

    sequence
  end

  defp await_delivery_lock(job) do
    event = Repo.get!(Event, job.args["event_id"])

    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "#{event.aggregate_type}:#{event.aggregate_id}:#{job.args["subscriber"]}"
    ])
  end
end
