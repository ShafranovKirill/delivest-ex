defmodule Delivest.FiscalTest do
  use DelivestWeb.ConnCase, async: true
  use Oban.Testing, repo: Delivest.Repo

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Fiscal
  alias Delivest.Fiscal.{BranchSettings, PollWorker, Receipt, RegisterWorker}
  alias Delivest.Features.Gate
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.AtolOnline
  alias Delivest.{Payments, Repo}

  setup do
    {:ok, _} = Delivest.Franchise.SettingsStore.save(%{fiscal_enabled: true})
    branch = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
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

    order = order_fixture(branch.id, price: 59_000)
    %{order: order, payments: Payments.list(order.id)}
  end

  defp stub_atol(sell) do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      cond do
        String.ends_with?(conn.request_path, "getToken") ->
          Req.Test.json(conn, %{"token" => "tok"})

        String.contains?(conn.request_path, "/report/") ->
          Req.Test.json(conn, %{
            "uuid" => "u-1",
            "status" => "done",
            "payload" => %{"fn_number" => "1"}
          })

        true ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(self(), {:atol_body, Jason.decode!(body)})
          sell.(conn)
      end
    end)
  end

  defp result(body), do: body |> AtolOnline.parse_callback() |> elem(2)

  require Ecto.Query

  defp from_receipt(id), do: Ecto.Query.from(r in Receipt, where: r.id == ^id)

  defp register(receipt), do: perform_job(RegisterWorker, %{"receipt_id" => receipt.id})

  defp set_atol_enabled(enabled) do
    Repo.insert!(
      %Gate{feature: "integration_atol", scope_key: "franchise", enabled: enabled},
      on_conflict: {:replace, [:enabled]},
      conflict_target: [:feature, :scope_key]
    )
  end

  test "network switch blocks new receipts and queued registration but reconciles a prior callback",
       %{conn: conn, order: order, payments: payments} do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))
    assert {:ok, receipt} = Fiscal.issue(order, payments)
    assert :ok = register(receipt)
    assert %Receipt{status: :wait, uuid: "u-1"} = Fiscal.get(receipt.id)

    set_atol_enabled(false)
    assert {:error, :disabled} = Fiscal.issue(order, payments)
    assert {:error, :disabled} = Fiscal.register(receipt)
    assert {:error, :disabled} = Fiscal.poll(receipt)
    assert {:snooze, 300} = perform_job(PollWorker, %{"receipt_id" => receipt.id})

    conn
    |> post("/integrations/fiscal/atol/cb-token", %{"uuid" => "u-1", "status" => "done"})
    |> json_response(200)

    assert %Receipt{status: :done} = Fiscal.get(receipt.id)
    set_atol_enabled(true)
    assert Delivest.Integrations.StaffAccess.allowed?(:atol)
  end

  test "a queued registration waits without changing the receipt when switched off",
       %{order: order, payments: payments} do
    assert {:ok, receipt} = Fiscal.issue(order, payments)
    set_atol_enabled(false)
    Req.Test.stub(Delivest.HTTP.Client, fn _ -> flunk("disabled receipt called ATOL") end)

    assert {:snooze, 300} = perform_job(RegisterWorker, %{"receipt_id" => receipt.id})
    assert %Receipt{status: :pending} = Fiscal.get(receipt.id)
  end

  test "a receipt is registered, then confirmed by the callback", %{
    conn: conn,
    order: order,
    payments: payments
  } do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))

    assert {:ok, %Receipt{status: :pending, kind: :sell, amount: 59_000} = receipt} =
             Fiscal.issue(order, payments, cashier: "Иван")

    assert_enqueued(worker: RegisterWorker, args: %{"receipt_id" => receipt.id})
    assert :ok = register(receipt)

    assert_received {:atol_body, %{"external_id" => id, "receipt" => body}}
    assert id == receipt.id

    assert %{"total" => 590, "payments" => [%{"type" => 0, "sum" => 590}], "cashier" => "Иван"} =
             body

    assert %Receipt{status: :wait, uuid: "u-1"} = Fiscal.get(receipt.id)
    assert_enqueued(worker: PollWorker, args: %{"receipt_id" => receipt.id})

    conn
    |> post("/integrations/fiscal/atol/wrong", %{"uuid" => "u-1", "status" => "done"})
    |> json_response(404)

    conn
    |> post("/integrations/fiscal/atol/cb-token", %{
      "uuid" => "u-1",
      "status" => "done",
      "payload" => %{"ofd_receipt_url" => "https://ofd/1"}
    })
    |> json_response(200)

    assert %Receipt{status: :done} = done = Fiscal.get(receipt.id)
    assert Receipt.ofd_url(done) == "https://ofd/1"
    assert [%{fiscalized_by: :us}] = Payments.list(order.id)
  end

  test "one receipt per order carries every payment", %{order: order, payments: [payment]} do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))

    split = [
      %{payment | amount: 30_000},
      %{id: Ecto.UUID.generate(), method: :card, amount: 29_000}
    ]

    {:ok, receipt} = Fiscal.issue(order, split)
    assert length(receipt.payment_ids) == 2
    :ok = register(receipt)

    assert_received {:atol_body, %{"receipt" => body}}
    assert body["payments"] == [%{"type" => 1, "sum" => 290}, %{"type" => 0, "sum" => 300}]
    assert {:error, %Ecto.Changeset{}} = Fiscal.issue(order, split)
  end

  test "the poll picks up the result", %{order: order, payments: payments} do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))
    {:ok, receipt} = Fiscal.issue(order, payments)
    :ok = register(receipt)

    assert :ok = perform_job(PollWorker, %{"receipt_id" => receipt.id})
    assert %Receipt{status: :done, payload: %{"fn_number" => "1"}} = Fiscal.get(receipt.id)
  end

  test "a validation error fails the receipt and it can be retried", %{
    order: order,
    payments: payments
  } do
    stub_atol(fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"error" => %{"code" => 32, "text" => "bad"}, "status" => "fail"})
    end)

    {:ok, receipt} = Fiscal.issue(order, payments)
    assert {:cancel, {:atol, 32, "bad"}} = register(receipt)
    assert %Receipt{status: :fail} = failed = Fiscal.get(receipt.id)

    staff = insert(:staff)
    assert {:ok, %Receipt{status: :pending, request: request}} = Fiscal.retry(failed, staff)
    assert request == failed.request
    assert [_failed, _retry] = Fiscal.list(order.id)
  end

  defp duplicate(body) do
    fn conn -> conn |> Plug.Conn.put_status(400) |> Req.Test.json(body) end
  end

  @duplicate_error %{"code" => 33, "text" => "exists", "type" => "system"}

  test "error 33 with a uuid waits for the existing receipt", %{order: order, payments: payments} do
    stub_atol(duplicate(%{"uuid" => "u-9", "error" => @duplicate_error}))
    {:ok, receipt} = Fiscal.issue(order, payments)

    assert :ok = register(receipt)
    assert %Receipt{status: :wait, uuid: "u-9", error: nil} = Fiscal.get(receipt.id)
    assert_enqueued(worker: PollWorker, args: %{"receipt_id" => receipt.id})
  end

  test "error 33 without a uuid does not fail the receipt", %{order: order, payments: payments} do
    stub_atol(duplicate(%{"error" => @duplicate_error}))
    {:ok, receipt} = Fiscal.issue(order, payments)

    assert :ok = register(receipt)
    assert %Receipt{status: :wait, uuid: nil} = Fiscal.get(receipt.id)

    assert :ok = perform_job(PollWorker, %{"receipt_id" => receipt.id})
    assert %Receipt{status: :wait, error: error} = Fiscal.get(receipt.id)
    assert error =~ receipt.id
    assert [_registered] = all_enqueued(worker: PollWorker)

    assert [%{id: id}] =
             Fiscal.pending_alerts(receipt.branch_id, DateTime.add(DateTime.utc_now(), 700))

    assert id == receipt.id
  end

  test "a worker killed after remote acceptance retries with the same external id", %{
    order: order,
    payments: payments
  } do
    remote = start_supervised!({Agent, fn -> %{accepted: MapSet.new(), attempts: []} end})
    parent = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      if String.ends_with?(conn.request_path, "getToken") do
        Req.Test.json(conn, %{"token" => "tok"})
      else
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        %{"external_id" => external_id} = Jason.decode!(raw)

        first? =
          Agent.get_and_update(remote, fn state ->
            first? = not MapSet.member?(state.accepted, external_id)

            {first?,
             %{
               state
               | accepted: MapSet.put(state.accepted, external_id),
                 attempts: [external_id | state.attempts]
             }}
          end)

        if first? do
          send(parent, {:remote_accepted, external_id, self()})

          receive do
            :return_provider_result ->
              Req.Test.json(conn, %{"uuid" => "u-accepted", "status" => "wait"})
          end
        else
          conn
          |> Plug.Conn.put_status(400)
          |> Req.Test.json(%{"error" => @duplicate_error})
        end
      end
    end)

    {:ok, receipt} = Fiscal.issue(order, payments)

    {child, monitor} =
      spawn_monitor(fn ->
        receive do
          :go -> register(receipt)
        end
      end)

    on_exit(fn -> Process.exit(child, :kill) end)
    :ok = Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), child)
    :ok = Req.Test.allow(Delivest.HTTP.Client, self(), child)
    send(child, :go)

    assert_receive {:remote_accepted, external_id, ^child}, 5_000
    assert external_id == receipt.id
    Process.exit(child, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^child, :killed}, 5_000

    assert %Receipt{status: :pending, uuid: nil} = Fiscal.get(receipt.id)
    assert :ok = register(receipt)
    assert %Receipt{status: :wait, uuid: nil} = Fiscal.get(receipt.id)
    assert [%Receipt{id: id}] = Fiscal.list(order.id)
    assert id == receipt.id

    assert %{accepted: accepted, attempts: [^external_id, ^external_id]} = Agent.get(remote, & &1)
    assert MapSet.size(accepted) == 1
  end

  test "a callback finds the receipt by external_id when the uuid is unknown", %{
    conn: conn,
    order: order,
    payments: payments
  } do
    stub_atol(duplicate(%{"error" => @duplicate_error}))
    {:ok, receipt} = Fiscal.issue(order, payments)
    :ok = register(receipt)

    conn
    |> post("/integrations/fiscal/atol/cb-token", %{
      "uuid" => "u-5",
      "external_id" => Ecto.UUID.generate(),
      "status" => "done"
    })
    |> json_response(404)

    conn
    |> post("/integrations/fiscal/atol/cb-token", %{
      "uuid" => "u-5",
      "external_id" => receipt.id,
      "status" => "done",
      "payload" => %{"fn_number" => "5"}
    })
    |> json_response(200)

    assert %Receipt{status: :done, uuid: "u-5"} = Fiscal.get(receipt.id)
  end

  test "a queue timeout registers the receipt again under a new external_id", %{
    order: order,
    payments: payments
  } do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))
    {:ok, receipt} = Fiscal.issue(order, payments)
    :ok = register(receipt)
    receipt = Fiscal.get(receipt.id)

    timeout = %{
      "uuid" => "u-1",
      "status" => "fail",
      "error" => %{"type" => "timeout", "code" => 0, "text" => "t"}
    }

    assert {:ok, %Receipt{status: :pending, retries: 1, uuid: nil}} =
             Fiscal.apply_result(receipt, result(timeout))

    expected = "#{receipt.id}-2"
    assert %Receipt{external_id: ^expected} = Fiscal.get(receipt.id)
    assert_enqueued(worker: RegisterWorker, args: %{"receipt_id" => receipt.id, "retry" => 1})

    assert :ok = register(receipt)
    assert_received {:atol_body, %{"external_id" => ^expected}}
  end

  test "a driver error is not retried and timeouts stop after three", %{
    order: order,
    payments: payments
  } do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))
    {:ok, receipt} = Fiscal.issue(order, payments)
    :ok = register(receipt)

    driver = %{
      "uuid" => "u-1",
      "status" => "fail",
      "error" => %{"type" => "driver", "code" => 0, "text" => "d"}
    }

    timeout = %{
      "uuid" => "u-1",
      "status" => "fail",
      "error" => %{"type" => "timeout", "code" => 0, "text" => "t"}
    }

    receipt = Fiscal.get(receipt.id)
    assert {:ok, %Receipt{status: :fail}} = Fiscal.apply_result(receipt, result(driver))

    for expected <- 1..3 do
      current = Fiscal.get(receipt.id)
      Repo.update_all(from_receipt(receipt.id), set: [status: :wait])
      current = %{current | status: :wait}

      assert {:ok, %Receipt{status: :pending, retries: ^expected}} =
               Fiscal.apply_result(current, result(timeout))
    end

    current = %{Fiscal.get(receipt.id) | status: :wait}

    assert {:ok, %Receipt{status: :fail, retries: 3}} =
             Fiscal.apply_result(current, result(timeout))
  end

  test "a done receipt is refunded once", %{order: order, payments: payments} do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-#{System.unique_integer()}", "status" => "done"}))
    {:ok, receipt} = Fiscal.issue(order, payments)
    :ok = register(receipt)

    staff = insert(:staff)
    done = Fiscal.get(receipt.id)

    assert {:ok, %Receipt{kind: :sell_refund, amount: 59_000, refund_of_id: refund_of}} =
             Fiscal.refund(done, staff)

    assert refund_of == receipt.id
    assert {:error, :already_refunded} = Fiscal.refund(done, staff)
  end

  test "branches without own fiscalization issue nothing", %{payments: payments} do
    other = insert(:branch)
    order = order_fixture(other.id)
    assert {:error, :not_own} = Fiscal.issue(order, payments)
  end

  test "completing the order issues one receipt", %{order: order} do
    staff = insert(:staff, name: "Мария", role: build(:role, permissions: ["admin"]))

    {:ok, order} =
      Enum.reduce([:accepted, :preparing, :ready, :completed], {:ok, order}, fn status,
                                                                                {:ok, o} ->
        Delivest.Oms.Orders.advance_order(o, status, {:staff, staff})
      end)

    deliver_events()
    assert [%Receipt{kind: :sell, status: :pending, request: request}] = Fiscal.list(order.id)
    assert request["receipt"]["cashier"] == "Мария"

    assert_enqueued(worker: RegisterWorker)
    assert [] = Fiscal.OrderSubscriber.payments(order, Fiscal.settings(order.branch_id))
  end

  test "the order card retries a failed receipt", %{conn: conn, order: order, payments: payments} do
    import Phoenix.LiveViewTest

    stub_atol(fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"error" => %{"code" => 32, "text" => "bad"}, "status" => "fail"})
    end)

    {:ok, receipt} = Fiscal.issue(order, payments)
    register(receipt)

    staff = insert(:staff, role: insert(:role, permissions: ["orders.read", "orders.update"]))

    branch = Repo.get!(Delivest.Identity.Branch, order.branch_id)
    insert(:staff_branch, staff: staff, branch: branch)

    {:ok, lv, _html} =
      live(
        init_test_session(conn, %{"staff_id" => staff.id}),
        ~p"/staff/b/#{branch}/orders/#{order.id}"
      )

    assert lv |> element("#shown-order #receipt-#{receipt.id}") |> render() =~ "32: bad"
    assert has_element?(lv, "#shown-order #order-balance-#{order.id}.staff-badge-ghost")
    assert has_element?(lv, "#shown-order #order-payments-#{order.id}")

    retry_button = "#shown-order #receipt-#{receipt.id} button[phx-click=retry_receipt]"
    refute has_element?(lv, retry_button)
    render_click(lv, "retry_receipt", %{"id" => receipt.id})
    assert [_failed] = Fiscal.list(order.id)

    accountant =
      insert(:staff, role: insert(:role, permissions: ["orders.read", "finance.receipts_retry"]))

    insert(:staff_branch, staff: accountant, branch: branch)

    {:ok, lv, _html} =
      live(
        init_test_session(conn, %{"staff_id" => accountant.id}),
        ~p"/staff/b/#{branch}/orders/#{order.id}"
      )

    lv |> element(retry_button) |> render_click()
    assert [_failed, %Receipt{status: :pending}] = Fiscal.list(order.id)
  end

  describe "correction" do
    setup %{order: order, payments: payments} do
      stub_atol(fn conn ->
        conn
        |> Plug.Conn.put_status(400)
        |> Req.Test.json(%{"error" => %{"code" => 32, "text" => "bad"}, "status" => "fail"})
      end)

      {:ok, receipt} = Fiscal.issue(order, payments)
      {:cancel, _reason} = register(receipt)
      %{failed: Fiscal.get(receipt.id)}
    end

    test "an administrator issues a correction of the failed receipt", %{failed: failed} do
      admin = insert(:staff, role: insert(:role, permissions: ["admin"]))

      assert {:ok, %Receipt{kind: :sell_correction, status: :pending, request: request} = fix} =
               Fiscal.correct(failed, admin)

      assert %{"correction_info" => %{"type" => "self", "base_date" => date}} =
               request["correction"]

      assert date =~ ~r/^\d{2}\.\d{2}\.\d{4}$/
      refute Map.has_key?(request, "receipt")
      assert request["correction"]["total"] == failed.request["receipt"]["total"]
      assert [] = Fiscal.pending_alerts(failed.branch_id) -- [failed]
      assert_enqueued(worker: RegisterWorker, args: %{"receipt_id" => fix.id})
    end

    test "other staff cannot correct and a done receipt is not corrected", %{
      failed: failed,
      order: order
    } do
      staff = insert(:staff, role: insert(:role, permissions: ["orders.update"]))
      assert {:error, :forbidden} = Fiscal.correct(failed, staff)
      assert {:error, :not_failed} = Fiscal.correct(%{failed | status: :done}, staff)
      assert [_failed] = Fiscal.list(order.id)
    end
  end

  test "disabled issuance preserves an existing receipt and lets registration drain", %{
    order: order,
    payments: payments
  } do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "wait"}))
    {:ok, receipt} = Fiscal.issue(order, payments)

    info = Repo.get_by!(BranchInfo, branch_id: order.branch_id)
    Repo.update!(BranchInfo.changeset(info, %{"fiscal" => %{"enabled" => false}}))
    Cachex.clear(:branch_cache)

    assert {:error, :not_own} = Fiscal.issue(order, payments)
    assert [^receipt] = Fiscal.list(order.id)
    assert :ok = register(receipt)
    assert %Receipt{status: :wait} = Fiscal.get(receipt.id)
  end

  test "disabled sales still allow refund of a registered own sale", %{
    order: order,
    payments: payments
  } do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "done"}))
    {:ok, sale} = Fiscal.issue(order, payments)
    :ok = register(sale)
    done = Fiscal.get(sale.id)

    info = Repo.get_by!(BranchInfo, branch_id: order.branch_id)
    Repo.update!(BranchInfo.changeset(info, %{"fiscal" => %{"enabled" => false}}))
    Cachex.clear(:branch_cache)

    staff = insert(:staff)
    assert {:error, :not_own} = Fiscal.issue(order, payments)
    assert {:ok, %Receipt{kind: :sell_refund, refund_of_id: id}} = Fiscal.refund(done, staff)
    assert id == sale.id
    assert {:error, :not_refundable} = Fiscal.refund(%{done | provider: "other"}, staff)
  end

  test "global switch stops new sales but drains an existing receipt and permits its refund", %{
    order: order,
    payments: payments
  } do
    stub_atol(&Req.Test.json(&1, %{"uuid" => "u-1", "status" => "done"}))
    {:ok, sale} = Fiscal.issue(order, payments)
    {:ok, _} = Delivest.Franchise.SettingsStore.save(%{fiscal_enabled: false})

    assert {:error, :not_own} = Fiscal.issue(order, payments)
    assert :ok = register(sale)
    done = Fiscal.get(sale.id)
    assert done.status == :done
    assert {:ok, %Receipt{kind: :sell_refund}} = Fiscal.refund(done, insert(:staff))
  end
end
