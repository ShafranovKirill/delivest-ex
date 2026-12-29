defmodule DelivestWeb.Staff.AthenaBaselineTest do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory
  import Delivest.OrderFixtures
  import Phoenix.LiveViewTest

  alias Delivest.Fiscal
  alias Delivest.Fiscal.Receipt
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.{Frontpad, Health, Zvonok}
  alias Delivest.Payments
  alias Delivest.Payments.Payment
  alias Delivest.Repo
  alias DelivestWeb.Staff.IntegrationLive.Presentation

  defp branch do
    branch = insert(:branch)
    info = Repo.insert!(%BranchInfo{branch_id: branch.id})
    %{branch | info: info}
  end

  defp payment(order, status \\ :paid) do
    Repo.insert!(%Payment{
      order_id: order.id,
      branch_id: order.branch_id,
      method: :cash,
      amount: 15_000,
      status: status
    })
  end

  defp receipt(order) do
    Repo.insert!(%Receipt{
      order_id: order.id,
      branch_id: order.branch_id,
      kind: :sell,
      provider: "atol",
      amount: 15_000,
      status: :done
    })
  end

  test "presentation context keeps network and branch status separate" do
    first = branch()
    second = branch()
    assert {:ok, _} = Health.report(:frontpad, first.id, Frontpad, :ok)
    assert {:ok, _} = Health.report(:frontpad, second.id, Frontpad, {:error, :unavailable})

    {network, _} = measure("presentation.network_empty", fn -> Presentation.context(nil) end)
    assert network.health == %{}
    assert {:ok, _} = Health.report(:zvonok, nil, Zvonok, :ok)

    {shared_network, _} =
      measure("presentation.network_populated", fn -> Presentation.context(nil) end)

    {first_context, _} =
      measure("presentation.branch_first", fn -> Presentation.context(first.id) end)

    {second_context, _} =
      measure("presentation.branch_second", fn -> Presentation.context(second.id) end)

    assert network.branch == nil
    assert network.crm != nil
    assert network.work == %{}
    assert network.activity == %{}
    refute Map.has_key?(network.health, "frontpad")
    assert shared_network.health["zvonok"].status == :ok
    refute Map.has_key?(shared_network.health, "frontpad")
    assert first_context.branch.id == first.id
    assert second_context.branch.id == second.id
    assert first_context.health["frontpad"].status == :ok
    assert second_context.health["frontpad"].status != :ok
    assert first_context.health["zvonok"].status == :ok
    assert second_context.health["zvonok"].status == :ok
    assert first_context.version != second_context.version
  end

  test "payment and fiscal page fixtures retain branch isolation and filter metadata" do
    first = branch()
    second = branch()
    selected_order = order_fixture(first.id)
    outsider_order = order_fixture(second.id)
    selected_payment = payment(selected_order)
    outsider_payment = payment(outsider_order)
    selected_receipt = receipt(selected_order)
    outsider_receipt = receipt(outsider_order)

    params = %{"status" => "paid"}

    {{payments, payment_page}, _} =
      measure("payments.filtered", fn -> Payments.list_branch_page(first.id, params) end)

    {{receipts, receipt_page}, _} =
      measure("fiscal.filtered", fn ->
        Fiscal.list_branch_page(first.id, %{"status" => "done"})
      end)

    assert Enum.map(payments, fn {row, _} -> row.id end) == [selected_payment.id]
    assert Enum.map(receipts, fn {row, _} -> row.id end) == [selected_receipt.id]
    refute Enum.any?(payments, fn {row, _} -> row.id == outsider_payment.id end)
    refute Enum.any?(receipts, fn {row, _} -> row.id == outsider_receipt.id end)
    assert payment_page.total == 1
    assert receipt_page.total == 1
  end

  test "payment register measures static, connected, filter and fresh connected mount", %{
    conn: conn
  } do
    first = branch()
    second = branch()
    staff = insert(:staff, role: insert(:role, permissions: ["finance.read", "orders.read"]))
    insert(:staff_branch, staff: staff, branch: first)
    selected_order = order_fixture(first.id)
    selected_payment = payment(selected_order)
    pending_payment = payment(order_fixture(first.id), :pending)
    outsider_payment = payment(order_fixture(second.id))
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    path = ~p"/staff/b/#{first}/finance/transactions"

    {rendered_conn, _} = measure("register.static", fn -> get(conn, path) end)
    assert html_response(rendered_conn, 200) =~ "transactions-page"

    {{:ok, view, _}, _} =
      measure("register.connected", fn -> live(rendered_conn) end, fn {:ok, view, _} ->
        view.pid
      end)

    assert has_element?(view, "#payment-row-#{selected_payment.id}")
    assert has_element?(view, "#payment-row-#{pending_payment.id}")
    refute has_element?(view, "#payment-row-#{outsider_payment.id}")

    {_, _} =
      measure(
        "register.filter",
        fn ->
          view
          |> form("#transactions-filter-form", %{"status" => "paid"})
          |> render_submit()
        end,
        fn _ -> view.pid end
      )

    patched = assert_patch(view)
    assert patched =~ "status=paid"
    assert has_element?(view, "#payment-row-#{selected_payment.id}")
    refute has_element?(view, "#payment-row-#{pending_payment.id}")
    refute has_element?(view, "#payment-row-#{outsider_payment.id}")

    # A new static response and connected mount at the filtered URL are a
    # deterministic reconnect proxy; browser transport recovery is not exercised.
    {reconnected_conn, _} = measure("register.reconnect_static", fn -> get(conn, patched) end)

    {{:ok, remounted, _}, _} =
      measure("register.reconnect_connected", fn -> live(reconnected_conn) end, fn {:ok, view, _} ->
        view.pid
      end)

    assert has_element?(remounted, "#payment-row-#{selected_payment.id}")
    refute has_element?(remounted, "#payment-row-#{pending_payment.id}")
    refute has_element?(remounted, "#payment-row-#{outsider_payment.id}")
  end

  defp measure(label, fun, pid_fn \\ fn _ -> self() end) do
    id = make_ref()
    parent = self()

    :ok =
      :telemetry.attach(
        id,
        [:delivest, :repo, :query],
        fn _, measurements, metadata, _ ->
          send(parent, {:baseline_query, id, self(), measurements, metadata.query})
        end,
        nil
      )

    started = System.monotonic_time()

    try do
      result = fun.()

      elapsed_us =
        System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond)

      :telemetry.detach(id)
      measured_pid = pid_fn.(result)
      queries = Enum.filter(drain_queries(id), fn {pid, _, _} -> pid == measured_pid end)
      assert queries != [], "#{label} returned no SQL telemetry events"

      sql_total_us =
        Enum.sum(
          Enum.map(queries, fn {_pid, times, _query} ->
            System.convert_time_unit(Map.get(times, :total_time, 0), :native, :microsecond)
          end)
        )

      if System.get_env("ATHENA_BASELINE") == "1" do
        IO.puts(
          "ATHENA_BASELINE #{label} sql=#{length(queries)} wall_us=#{elapsed_us} sql_total_us=#{sql_total_us}"
        )
      end

      {result, %{sql: length(queries), wall_us: elapsed_us, sql_total_us: sql_total_us}}
    after
      :telemetry.detach(id)
    end
  end

  defp drain_queries(id, acc \\ []) do
    receive do
      {:baseline_query, ^id, pid, measurements, query} ->
        drain_queries(id, [{pid, measurements, query} | acc])
    after
      0 -> acc
    end
  end
end
