defmodule Delivest.Identity.ReloadBranchForStaffTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Identity
  alias Delivest.Identity.Branch

  test "reload bypasses stale branch cache and includes latest info" do
    branch = insert(:branch, name: "Before")
    info = Repo.insert!(%Branch.BranchInfo{branch_id: branch.id, city: "Before"})
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, cached} = Identity.get_branch(branch.id, preload: :info)
    assert cached.name == "Before"
    assert cached.info.city == "Before"
    Cachex.put(:branch_cache, branch.id, cached)

    branch |> Ecto.Changeset.change(name: "After") |> Repo.update!()
    info |> Ecto.Changeset.change(city: "After") |> Repo.update!()
    assert {:ok, stale} = Identity.get_branch(branch.id, preload: :info)
    assert stale.name == "Before"

    assert {:ok, current} = Identity.reload_branch_for_staff(staff, branch.id)
    assert current.name == "After"
    assert current.info.city == "After"
  end

  test "fresh reload uses no more SQL queries than the previous component path" do
    branch = insert(:branch)
    Repo.insert!(%Branch.BranchInfo{branch_id: branch.id})
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read"]))
    insert(:staff_branch, staff: staff, branch: branch)

    handler = "reload-branch-queries-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        fn _, _, _, pid ->
          if self() == pid,
            do:
              Process.put(
                :reload_branch_query_count,
                Process.get(:reload_branch_query_count, 0) + 1
              )
        end,
        self()
      )

    try do
      Process.put(:reload_branch_query_count, 0)

      Repo.transaction(fn ->
        assert :ok = Identity.authorize(Identity.fresh_staff(staff), "branches.read", branch.id)
        branch |> then(&Repo.get!(Branch, &1.id)) |> Repo.preload(:info)
      end)

      previous = Process.get(:reload_branch_query_count)
      # Five reads plus transaction begin/commit in both paths.
      assert previous == 7

      Process.put(:reload_branch_query_count, 0)

      assert {:ok, {:ok, _}} =
               Repo.transaction(fn -> Identity.reload_branch_for_staff(staff, branch.id) end)

      current = Process.get(:reload_branch_query_count)
      assert current == 7
      assert current <= previous
    after
      :telemetry.detach(handler)
      Process.delete(:reload_branch_query_count)
    end
  end

  test "reload refuses revoked rights and deleted branches" do
    branch = insert(:branch)
    role = insert(:role, permissions: ["branches.read"])
    staff = insert(:staff, role: role)
    grant = insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} = Identity.reload_branch_for_staff(staff, branch.id)

    Repo.delete!(grant)
    assert {:error, :forbidden} = Identity.reload_branch_for_staff(staff, branch.id)

    insert(:staff_branch, staff: staff, branch: branch)
    role = role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()
    assert {:error, :forbidden} = Identity.reload_branch_for_staff(staff, branch.id)

    role |> Ecto.Changeset.change(permissions: ["branches.read"]) |> Repo.update!()
    assert {:error, :forbidden} = Identity.reload_branch_for_staff(staff, Ecto.UUID.generate())
    assert {:error, :forbidden} = Identity.reload_branch_for_staff(staff, nil)

    branch
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now() |> DateTime.truncate(:second))
    |> Repo.update!()

    assert {:error, :not_found} = Identity.reload_branch_for_staff(staff, branch.id)
  end
end
