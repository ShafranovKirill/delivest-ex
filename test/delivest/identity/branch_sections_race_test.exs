defmodule Delivest.Identity.BranchSectionsRaceTest do
  use ExUnit.Case, async: false

  import Delivest.Factory
  import Ecto.Query

  alias Delivest.{Identity, Intake, Repo}
  alias Delivest.Audit.Event
  alias Delivest.Identity.{Branch, Role, Staff, StaffBranch}
  alias Delivest.Identity.Branch.BranchInfo
  alias Ecto.Adapters.SQL.Sandbox

  for first <- [:profile, :intake] do
    test "concurrent #{first} then other section keeps both patches" do
      first = unquote(first)

      Sandbox.unboxed_run(Repo, fn ->
        {:ok, {branch, staff}} =
          Repo.transaction(fn ->
            branch = insert(:branch)
            Repo.insert!(%BranchInfo{branch_id: branch.id})
            role = insert(:role, permissions: ["branches.update", "orders.update"])
            staff = insert(:staff, role: role)
            Repo.insert!(%StaffBranch{staff_id: staff.id, branch_id: branch.id})
            {branch, staff}
          end)

        on_exit(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transaction(fn ->
              Repo.delete_all(from(e in Event, where: e.branch_id == ^branch.id))
              Repo.delete_all(from(i in BranchInfo, where: i.branch_id == ^branch.id))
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
                  [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                  send(parent, {:contender, pid})

                  result =
                    case first do
                      :profile ->
                        Identity.update_intake(staff, branch, fn _ -> %{load_minutes: 20} end)

                      :intake ->
                        Identity.update_branch(staff, branch, %{}, %{city: "Kazan"})
                    end

                  send(parent, {:result, result})
                  result
                end)
              end)

            assert_receive {:contender, pid}, 5_000
            await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)

            case first do
              :profile ->
                assert {:ok, _} = Identity.update_branch(staff, branch, %{}, %{city: "Kazan"})

              :intake ->
                assert {:ok, _} =
                         Identity.update_intake(staff, branch, fn _ -> %{load_minutes: 20} end)
            end

            contender
          end)

        assert_receive {:result, {:ok, _}}, 10_000
        assert {:ok, _} = Task.await(contender, 10_000)
        info = Repo.get_by!(BranchInfo, branch_id: branch.id)
        assert info.city == "Kazan"
        assert info.intake.load_minutes == 20
      end)
    end
  end

  test "intake patch rechecks access after waiting on the branch lock" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {branch, staff}} =
        Repo.transaction(fn ->
          branch = insert(:branch)
          Repo.insert!(%BranchInfo{branch_id: branch.id})
          role = insert(:role, permissions: ["orders.update"])
          staff = insert(:staff, role: role)
          Repo.insert!(%StaffBranch{staff_id: staff.id, branch_id: branch.id})
          {branch, staff}
        end)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            Repo.delete_all(from(i in BranchInfo, where: i.branch_id == ^branch.id))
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
                [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                send(parent, {:contender, pid})
                result = Intake.start_load(staff, branch, 20, 30)
                send(parent, {:result, result})
                result
              end)
            end)

          assert_receive {:contender, pid}, 5_000
          await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)
          Repo.delete_all(from(g in StaffBranch, where: g.staff_id == ^staff.id))
          contender
        end)

      assert_receive {:result, {:error, :forbidden}}, 10_000
      assert {:error, :forbidden} = Task.await(contender, 10_000)
      assert Repo.get_by!(BranchInfo, branch_id: branch.id).intake.load_minutes == 0
      assert Repo.aggregate(from(e in Event, where: e.branch_id == ^branch.id), :count) == 0
    end)
  end

  defp await_blocked(pid, deadline) do
    [[blocked]] = Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows

    unless blocked do
      assert System.monotonic_time(:millisecond) < deadline,
             "section updater never waited on the first connection"

      Process.sleep(10)
      await_blocked(pid, deadline)
    end
  end
end
