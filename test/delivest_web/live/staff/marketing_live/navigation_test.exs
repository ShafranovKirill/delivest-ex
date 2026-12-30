defmodule DelivestWeb.Staff.MarketingLive.NavigationTest do
  use DelivestWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias DelivestWeb.Staff.MarketingLive.Navigation

  for count <- [1, 20] do
    test "marketing links for #{count} branches stay out of render SQL", %{conn: conn} do
      branches = for _ <- 1..unquote(count), do: insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["stocks.read"]))
      for branch <- branches, do: insert(:staff_branch, staff: staff, branch: branch)
      conn = init_test_session(conn, %{"staff_id" => staff.id})
      {:ok, view, _} = live(conn, "/staff/marketing")

      socket = :sys.get_state(view.pid).socket
      assert length(socket.assigns.marketing_branch_links) == unquote(count)

      handler = make_ref()

      :ok =
        :telemetry.attach(
          handler,
          [:delivest, :repo, :query],
          &__MODULE__.record_query/4,
          {self(), self()}
        )

      on_exit(fn -> :telemetry.detach(handler) end)
      refreshed = Navigation.refresh_links(socket, :hub)
      assert length(drain_queries()) in 1..3

      for _ <- 1..2 do
        assert render_component(&Navigation.navigation/1,
                 staff: refreshed.assigns.current_staff,
                 branches: refreshed.assigns.staff_branches,
                 links: refreshed.assigns.marketing_branch_links,
                 branch: nil,
                 active: :hub,
                 part: :branches
               ) =~ "marketing-branches"
      end

      assert drain_queries() == []
    end
  end

  test "hub drops a selected branch after its staff assignment is removed", %{conn: conn} do
    branch = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["stocks.read"]))
    assignment = insert(:staff_branch, staff: staff, branch: branch)
    insert(:staff_branch, staff: staff, branch: other)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/marketing?branch=#{branch.slug}&section=stocks")
    assert has_element?(view, "#marketing-branches")

    Delivest.Repo.delete!(assignment)
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :staff_updated)
    assert_redirect(view, "/staff/marketing")
  end

  test "hub clears links and exits when all marketing access is revoked", %{conn: conn} do
    branch = insert(:branch)
    role = insert(:role, permissions: ["stocks.read"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, view, _} = live(conn, "/staff/marketing")

    role |> Ecto.Changeset.change(permissions: []) |> Delivest.Repo.update!()
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :role_updated)
    assert_redirect(view, "/staff/dashboard")
  end

  @doc false
  def record_query(_, _, %{query: query}, {view_pid, parent}) do
    if self() == view_pid, do: send(parent, {:marketing_render_query, query})
  end

  defp drain_queries(acc \\ []) do
    receive do
      {:marketing_render_query, query} -> drain_queries([query | acc])
    after
      0 -> acc
    end
  end
end
