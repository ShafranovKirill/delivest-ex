defmodule DelivestWeb.Staff.OrderLive.RefreshQueriesTest do
  use DelivestWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Features
  alias Delivest.Identity.Roles

  @permissions ~w(statistics.read statistics.network orders.read orders.update orders.cook
    orders.deliver integrations.read marketing.read)

  test "connected queue bounds repeated branch checks and reflects branch and role changes", %{
    conn: conn
  } do
    first = insert(:branch)
    second = insert(:branch)
    role = insert(:role, permissions: @permissions)
    staff = insert(:staff, role: role)
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: first)
    insert(:staff_branch, staff: staff, branch: second)

    order = order_fixture(first.id)
    assert {:ok, _} = Features.configure("couriers", :franchise, true, actor: "host")
    assert {:ok, _} = Features.configure("couriers", {:branch, first.id}, true, actor: "host")

    admin_conn =
      init_test_session(conn, %{"staff_id" => admin.id, "active_branch_id" => first.id})

    {:ok, admin_view, _} = live(admin_conn, ~p"/staff/b/#{first}/orders")
    observe_queries(admin_view)

    for i <- 1..10 do
      send(admin_view.pid, :refresh_orders)
      assert has_element?(admin_view, "#orders-#{order.id}")
      assert_branch_queries(admin_view, {"admin", i})
    end

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => first.id})
    {:ok, view, html} = live(conn, ~p"/staff/b/#{first}/orders")
    assert html =~ first.name
    assert has_element?(view, "#intake-menu")
    observe_queries(view)

    for i <- 1..10 do
      send(view.pid, :refresh_orders)
      assert has_element?(view, "#orders-#{order.id}")
      assert_branch_queries(view, {"staff", i})
    end

    {:ok, other_view, html} = live(conn, ~p"/staff/b/#{second}/orders")
    assert html =~ second.name
    observe_queries(other_view)
    send(other_view.pid, :refresh_orders)
    refute has_element?(other_view, "#orders-#{order.id}")
    assert_branch_queries(other_view, "after branch change")

    assert {:ok, restricted} = Roles.update_role(admin, role, %{permissions: ["orders.read"]})
    refute has_element?(view, "#intake-menu")
    assert_branch_queries(view, "role update")

    send(view.pid, :refresh_orders)
    assert has_element?(view, "#orders-#{order.id}")
    assert_branch_queries(view, "after role update")

    assert {:ok, restored} =
             Roles.update_role(admin, restricted, %{permissions: ~w(orders.read orders.update)})

    assert has_element?(view, "#intake-menu")
    assert {:ok, _} = Roles.update_role(admin, restored, %{permissions: ["statistics.read"]})
    assert_redirect(view, ~p"/staff/b/#{first}/dashboard")
    assert_redirect(other_view, ~p"/staff/b/#{second}/dashboard")
  end

  defp observe_queries(view) do
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        &__MODULE__.record_view_query/4,
        {view.pid, self()}
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  @doc false
  def record_view_query(_, _, %{query: query, params: params}, {view, parent}) do
    if self() == view, do: send(parent, {:view_query, view, query, params})
  end

  defp assert_branch_queries(view, label) do
    queries = drain(view.pid)

    counts =
      queries
      |> Enum.filter(fn {q, _} ->
        String.starts_with?(q, "SELECT TRUE") and String.contains?(q, ~s(FROM "branches"))
      end)
      |> Enum.frequencies()
      |> Map.values()

    assert counts != [] and Enum.max(counts) <= 2

    if System.get_env("EXPLAIN_REPORT_SQL") == "1" do
      gates = Enum.count(queries, fn {q, _} -> String.contains?(q, ~s(FROM "feature_gates")) end)
      IO.puts("LiveView SQL " <> inspect({label, length(queries), gates, List.to_tuple(counts)}))
    end
  end

  defp drain(view, acc \\ []) do
    receive do
      {:view_query, ^view, query, params} -> drain(view, [{query, params} | acc])
    after
      0 -> acc
    end
  end
end
