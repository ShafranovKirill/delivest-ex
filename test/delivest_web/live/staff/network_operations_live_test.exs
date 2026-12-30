defmodule DelivestWeb.Staff.NetworkOperationsLiveTest do
  use DelivestWeb.ConnCase, async: false

  @moduletag :repeatable_read

  import Phoenix.LiveViewTest
  import Delivest.OrderFixtures
  import Delivest.Factory

  alias Delivest.Features

  @reports ~w(money payments refunds receipts delivery promotions loyalty)

  test "each network operations page opens for franchise reader and administrator", %{conn: conn} do
    branch = insert(:branch)

    for key <- ~w(promotions loyalty),
        do: assert({:ok, _} = Features.configure(key, {:branch, branch.id}, true, actor: "host"))

    for permissions <- [["franchise.read"], ["admin"]] do
      staff = insert(:staff, role: insert(:role, permissions: permissions))
      role_conn = init_test_session(conn, %{"staff_id" => staff.id})

      for report <- @reports do
        path = "/staff/network/" <> report
        {:ok, view, _} = live(role_conn, path <> "?period=today")
        render_async(view)
        assert has_element?(view, "#network-operations")
        assert has_element?(view, "#network-operations-rows")
        assert has_element?(view, "#staff-page-header")

        assert has_element?(
                 view,
                 "#sidebar-group-network_reports [aria-current='page'][href^='#{path}']"
               )

        refute has_element?(view, "#network-operations [phx-click='refund']")
        refute has_element?(view, "#network-operations [phx-click='delete']")
      end
    end
  end

  test "other read roles cannot enter finance or operations network reports", %{conn: conn} do
    for permissions <- [["statistics.read", "statistics.network"], ["finance.read"], []] do
      staff = insert(:staff, role: insert(:role, permissions: permissions))
      role_conn = init_test_session(conn, %{"staff_id" => staff.id})

      for report <- @reports do
        assert {:error, {:redirect, %{to: target}}} = live(role_conn, "/staff/network/" <> report)
        refute String.starts_with?(target, "/staff/network")
      end
    end
  end

  test "period and page query stay local and branch filter is stripped", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    assert {:error, {:redirect, %{to: "/staff/network/payments?period=today"}}} =
             live(conn, "/staff/network/payments?period=today&branch_id=forged")

    {:ok, view, _} = live(conn, "/staff/network/payments?period=today")

    render_async(view)

    view
    |> form("#network-operations-period", %{"period" => %{"period" => "yesterday"}})
    |> render_change()

    assert String.starts_with?(assert_patch(view), "/staff/network/payments?period=yesterday")
    assert has_element?(view, "#network-operations-rows")
  end

  test "revoking franchise read closes an open finance report", %{conn: conn} do
    role = insert(:role, permissions: ["franchise.read"])
    staff = insert(:staff, role: role)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/money?period=today")
    render_async(view)
    parent = self()
    period = :sys.get_state(view.pid).socket.assigns.period

    report_task =
      Task.async(fn ->
        result = Delivest.Analytics.NetworkOperations.read(staff, "money", period)
        send(parent, :report_ready)

        receive do
          :deliver_report -> {:ok, {result, %{branch: "stale"}}}
        end
      end)

    Ecto.Adapters.SQL.Sandbox.allow(Delivest.Repo, self(), report_task.pid)
    assert_receive :report_ready
    role |> Ecto.Changeset.change(permissions: []) |> Delivest.Repo.update!()
    Cachex.del(:staff_cache, staff.id)

    stale_socket =
      view.pid
      |> :sys.get_state()
      |> Map.fetch!(:socket)
      |> Phoenix.Component.assign(:loading, true)

    request = {:network_report, make_ref()}
    stale_socket = Phoenix.Component.assign(stale_socket, :report_request, request)

    send(report_task.pid, :deliver_report)
    late_success = Task.await(report_task)
    assert {:ok, {{:ok, _report}, _branches}} = late_success

    for late_result <- [
          late_success,
          {:ok, {{:error, :stale}, %{branch: "stale"}}},
          {:exit, :stale}
        ] do
      assert {:noreply, cleared} =
               DelivestWeb.Staff.NetworkOperationsLive.handle_async(
                 request,
                 late_result,
                 stale_socket
               )

      assert cleared.assigns.report == nil
      assert cleared.assigns.branches == %{}
      assert cleared.assigns.error == nil
      assert cleared.assigns.loading == false
    end

    send(view.pid, :role_updated)
    assert_redirect(view)
    assert {:error, {:redirect, _}} = live(conn, "/staff/network/money?period=today")
  end

  test "period and page size survive a new live mount; out of range page clamps", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    path = "/staff/network/payments?period=yesterday&page=100&page_size=50"
    {:ok, view, _} = live(conn, path)
    render_async(view)
    canonical = assert_patch(view)
    assert canonical == "/staff/network/payments?page=1&page_size=50&period=yesterday"
    render_async(view)

    assert has_element?(
             view,
             "#network-operations-period-select option[value='yesterday'][selected]"
           )

    assert :sys.get_state(view.pid).socket.assigns.report.page == 1
    assert :sys.get_state(view.pid).socket.assigns.report.page_size == 50
    {:ok, remounted, _} = live(conn, canonical)
    render_async(remounted)

    assert has_element?(
             remounted,
             "#network-operations-period-select option[value='yesterday'][selected]"
           )
  end

  test "payment rows paginate and disclose recorded time when event time is missing", %{
    conn: conn
  } do
    branch = insert(:branch)
    order = order_fixture(branch.id)

    for _ <- 1..21 do
      Delivest.Repo.insert!(%Delivest.Payments.Payment{
        order_id: order.id,
        branch_id: branch.id,
        method: :card,
        amount: 1_000,
        status: :pending,
        inserted_at: ~U[2026-11-22 10:00:00Z]
      })
    end

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    path = "/staff/network/payments?period=custom&from=2026-11-22&to=2026-11-22"
    {:ok, view, _} = live(conn, path)
    render_async(view)
    assert has_element?(view, "#network-operations-pagination")
    assert has_element?(view, "#network-operations-rows-table tbody tr:nth-child(20)")
    assert render(view) =~ "Recorded time; event time unavailable"
    assert has_element?(view, "#network-operations-pagination a[href*='page=2']")
    view |> form("#network-operations-page-size", %{"page_size" => "50"}) |> render_change()
    resized = assert_patch(view)
    assert resized =~ "page=1"
    assert resized =~ "page_size=50"
    render_async(view)
    assert has_element?(view, "#network-operations-rows-table tbody tr:nth-child(21)")
    refute has_element?(view, "#network-operations-pagination [data-slot='pagination-nav']")

    for legacy_size <- ["10", "25"] do
      assert {:error, {:redirect, %{to: normalized}}} =
               live(conn, path <> "&page=999&page_size=" <> legacy_size)

      assert normalized ==
               "/staff/network/payments?from=2026-11-22&page=999&page_size=20&period=custom&to=2026-11-22"

      {:ok, legacy, _} = live(conn, normalized)
      render_async(legacy)

      assert assert_patch(legacy) ==
               "/staff/network/payments?from=2026-11-22&page=2&page_size=20&period=custom&to=2026-11-22"

      render_async(legacy)
      assert :sys.get_state(legacy.pid).socket.assigns.report.page_size == 20
      assert :sys.get_state(legacy.pid).socket.assigns.report.page == 2
    end
  end

  test "failed fiscal receipt shows provider error without an operation control", %{conn: conn} do
    branch = insert(:branch)
    order = order_fixture(branch.id)

    Delivest.Repo.insert!(%Delivest.Fiscal.Receipt{
      order_id: order.id,
      branch_id: branch.id,
      kind: :sell,
      provider: "provider-x",
      amount: 10_000,
      status: :fail,
      error: "provider failure",
      inserted_at: ~U[2026-11-22 10:00:00Z]
    })

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, view, _} =
      live(conn, "/staff/network/receipts?period=custom&from=2026-11-22&to=2026-11-22")

    assert has_element?(view, "#network-operations-rows td", "provider failure")
    assert has_element?(view, "#network-operations-rows td", "provider-x")
    refute has_element?(view, "#network-operations button[phx-click='retry_receipt']")
  end

  test "money keeps method rows distinct and refund shows payment and recorded time", %{
    conn: conn
  } do
    branch = insert(:branch)
    order = order_fixture(branch.id)

    card =
      Delivest.Repo.insert!(%Delivest.Payments.Payment{
        order_id: order.id,
        branch_id: branch.id,
        method: :card,
        amount: 100_000,
        status: :paid,
        paid_at: ~U[2026-11-22 10:00:00Z]
      })

    Delivest.Repo.insert!(%Delivest.Payments.Payment{
      order_id: order.id,
      branch_id: branch.id,
      method: :cash,
      amount: 5_000,
      status: :paid,
      paid_at: ~U[2026-11-22 10:00:00Z]
    })

    Delivest.Repo.insert!(%Delivest.Payments.Refund{
      payment_id: card.id,
      order_id: order.id,
      amount: 10_000,
      status: :pending,
      inserted_at: ~U[2026-11-22 11:00:00Z]
    })

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    query = "?period=custom&from=2026-11-22&to=2026-11-22"
    {:ok, money, _} = live(conn, "/staff/network/money" <> query)
    render_async(money)
    assert has_element?(money, "#money-#{branch.id}-card")
    assert has_element?(money, "#money-#{branch.id}-cash")
    {:ok, refunds, _} = live(conn, "/staff/network/refunds" <> query)
    render_async(refunds)
    assert has_element?(refunds, "#network-operations-rows-table td", card.id)
    assert render(refunds) =~ "Recorded time; event time unavailable"
  end

  test "feature changes refresh partial module coverage and clear disabled reports", %{conn: conn} do
    first = insert(:branch)
    second = insert(:branch)

    for branch <- [first, second] do
      for feature <- ~w(promotions loyalty) do
        assert {:ok, _} = Features.configure(feature, {:branch, branch.id}, true, actor: "host")
      end
    end

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, promotions, _} = live(conn, "/staff/network/promotions?period=today")
    render_async(promotions)
    refute has_element?(promotions, "#network-operations-module-coverage")

    assert {:ok, _} = Features.configure("promotions", {:branch, second.id}, false, actor: "host")
    Phoenix.PubSub.broadcast(Delivest.PubSub, "features:changed", :features_changed)
    render_async(promotions)
    assert has_element?(promotions, "#network-operations-module-coverage")
    assert has_element?(promotions, "#network-operations-partial")

    assert {:ok, _} = Features.configure("promotions", {:branch, first.id}, false, actor: "host")
    Phoenix.PubSub.broadcast(Delivest.PubSub, "features:changed", :features_changed)
    render_async(promotions)
    assert has_element?(promotions, "#network-operations-error")
    refute has_element?(promotions, "#network-operations-rows")

    refute has_element?(
             promotions,
             "#sidebar-group-network_reports a[href^='/staff/network/promotions']"
           )

    assert {:ok, _} = Features.configure("promotions", {:branch, first.id}, true, actor: "host")
    promotions |> element("#network-operations-retry") |> render_click()
    render_async(promotions)
    assert has_element?(promotions, "#network-operations-rows")
    assert has_element?(promotions, "#network-operations-module-coverage")
  end

  test "rapid period changes keep the latest report", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/payments?period=today")

    view
    |> form("#network-operations-period", %{"period" => %{"period" => "yesterday"}})
    |> render_change()

    assert String.contains?(assert_patch(view), "period=yesterday")

    view
    |> form("#network-operations-period", %{"period" => %{"period" => "week"}})
    |> render_change()

    assert String.contains?(assert_patch(view), "period=week")
    render_async(view)
    assert :sys.get_state(view.pid).socket.assigns.preset == "week"

    assert :sys.get_state(view.pid).socket.assigns.report.period ==
             Delivest.Analytics.resolve_period("week")
  end

  test "A1 B A2 ignores old success and errors, then permits retry", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/payments?period=today")
    render_async(view)
    old_socket = :sys.get_state(view.pid).socket
    old_report = old_socket.assigns.report
    socket_without_transport = %{old_socket | transport_pid: nil}
    report_live = DelivestWeb.Staff.NetworkOperationsLive
    base_url = "http://www.example.com/staff/network/payments"

    {:noreply, socket_a1} =
      report_live.handle_params(
        %{"period" => "today"},
        base_url <> "?period=today",
        socket_without_transport
      )

    a1 = socket_a1.assigns.report_request

    {:noreply, socket_b} =
      report_live.handle_params(
        %{"period" => "yesterday"},
        base_url <> "?period=yesterday",
        socket_a1
      )

    b = socket_b.assigns.report_request

    {:noreply, socket_a2} =
      report_live.handle_params(%{"period" => "today"}, base_url <> "?period=today", socket_b)

    a2 = socket_a2.assigns.report_request
    assert a1 != b and b != a2 and a1 != a2
    assert socket_a2.assigns.report == nil

    for {request, result} <- [
          {a1, {:ok, {{:ok, old_report}, %{old: "stale"}}}},
          {b, {:ok, {{:error, :stale}, %{old: "stale"}}}},
          {a1, {:exit, :stale}}
        ] do
      assert {:noreply, unchanged} =
               report_live.handle_async(request, result, socket_a2)

      assert unchanged.assigns.report == nil
      assert unchanged.assigns.report_request == a2
    end

    assert {:noreply, completed} =
             report_live.handle_async(
               a2,
               {:ok, {{:ok, old_report}, old_socket.assigns.branches}},
               socket_a2
             )

    assert completed.assigns.report_request == nil

    assert {:noreply, unchanged} =
             report_live.handle_async(
               a1,
               {:ok, {{:ok, old_report}, %{old: "stale"}}},
               completed
             )

    assert unchanged.assigns.report == old_report

    {:noreply, retry_socket} = report_live.handle_event("retry", %{}, completed)
    retry = retry_socket.assigns.report_request
    assert retry != a2

    assert {:noreply, failed} =
             report_live.handle_async(
               retry,
               {:exit, :retry_failed},
               retry_socket
             )

    assert failed.assigns.report_request == nil
    assert failed.assigns.report == nil
  end

  test "disabling loyalty in every branch clears the open report", %{conn: conn} do
    branch = insert(:branch)
    assert {:ok, _} = Features.configure("loyalty", {:branch, branch.id}, true, actor: "host")
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/network/loyalty?period=today")
    render_async(view)
    assert has_element?(view, "#network-loyalty-summary")
    assert {:ok, _} = Features.configure("loyalty", {:branch, branch.id}, false, actor: "host")
    Phoenix.PubSub.broadcast(Delivest.PubSub, "features:changed", :features_changed)
    render_async(view)
    assert has_element?(view, "#network-operations-error")
    refute has_element?(view, "#network-loyalty-summary")
  end
end
