defmodule Delivest.Identity.BranchAccessRaceTest do
  use ExUnit.Case, async: false

  import Delivest.Factory
  import Ecto.Query

  alias Delivest.{Identity, Repo}
  alias Delivest.Identity.{Branch, Role, Staff, StaffBranch}
  alias Ecto.Adapters.SQL.Sandbox

  test "branch update rereads a grant revoked while waiting on the branch lock" do
    race_update(true)
  end

  test "branch update may proceed after the same wait when the grant remains" do
    race_update(false)
  end

  defp race_update(revoke?) do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {branch, staff}} =
        Repo.transaction(fn ->
          branch = insert(:branch)
          role = insert(:role, permissions: ["branches.update"])
          staff = insert(:staff, role: role)
          Repo.insert!(%StaffBranch{staff_id: staff.id, branch_id: branch.id})
          {branch, staff}
        end)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            Repo.delete_all(from(g in StaffBranch, where: g.staff_id == ^staff.id))
            Repo.delete!(Repo.get!(Staff, staff.id))
            Repo.delete!(Repo.get!(Role, staff.role_id))
            Repo.delete!(Repo.get!(Branch, branch.id))
          end)
        end)
      end)

      parent = self()

      {:ok, contender} =
        Repo.transaction(fn ->
          Repo.query!("SELECT id FROM branches WHERE id = $1 FOR UPDATE", [
            Ecto.UUID.dump!(branch.id)
          ])

          contender =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                Repo.transaction(fn ->
                  [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                  send(parent, {:contender, pid})
                  result = Identity.update_branch(staff, branch, %{"name" => "Waited edit"}, %{})
                  send(parent, {:result, result})
                  Repo.rollback(:test_cleanup)
                end)
              end)
            end)

          assert_receive {:contender, pid}, 5_000
          await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)

          if revoke? do
            Repo.delete_all(
              from(g in StaffBranch,
                where: g.staff_id == ^staff.id and g.branch_id == ^branch.id
              )
            )
          end

          contender
        end)

      assert_receive {:result, result}, 10_000
      assert {:error, :test_cleanup} = Task.await(contender, 10_000)

      if revoke? do
        assert result == {:error, :forbidden}
      else
        assert match?({:ok, %Branch{name: "Waited edit"}}, result)
      end

      assert Repo.get!(Branch, branch.id).name == branch.name
    end)
  end

  defp await_blocked(pid, deadline) do
    [[blocked]] = Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows

    unless blocked do
      assert System.monotonic_time(:millisecond) < deadline,
             "branch updater never waited on the first connection"

      # Polling only; pg_blocking_pids is the ordering barrier.
      Process.sleep(10)
      await_blocked(pid, deadline)
    end
  end
end
