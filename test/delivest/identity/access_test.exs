defmodule Delivest.Identity.AccessTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Identity.Access
  alias Delivest.Identity.Branches

  test "fresh scope refuses empty, malformed, unassigned, and archived branches" do
    branch = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, [id]} = Access.authorize_all(staff, "branches.update", [branch.id])
    assert id == branch.id
    granted = insert(:branch)
    insert(:staff_branch, staff: staff, branch: granted)

    assert {:ok, [first, second]} =
             Access.authorize_all(staff, "branches.update", [branch.id, granted.id, branch.id])

    assert {first, second} == {branch.id, granted.id}
    assert {:error, :forbidden} = Access.authorize_all(staff, "branches.update", [])
    assert {:error, :forbidden} = Access.authorize_all(staff, "branches.update", [nil])

    assert {:error, :forbidden} =
             Access.authorize_all(staff, "branches.update", [branch.id, other.id])

    branch
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
    |> Repo.update!()

    assert {:error, :forbidden} = Access.authorize_all(staff, "branches.update", [branch.id])
  end

  test "fresh scope observes revoked role and grant, including after lock" do
    branch = insert(:branch)
    role = insert(:role, permissions: ["branches.update"])
    staff = insert(:staff, role: role)
    grant = insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} = Access.authorize_scopes(staff, [{"branches.update", [branch.id]}])
    Repo.delete!(grant)

    assert {:error, :forbidden} =
             Access.authorize_scopes(staff, [{"branches.update", [branch.id]}], :after_lock)

    insert(:staff_branch, staff: staff, branch: branch)
    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} = Access.authorize_all(staff, "branches.update", [branch.id])
    assert {:error, :forbidden} = Access.authorize_all(nil, "branches.update", [branch.id])
  end

  test "branch list drops revoked grants from a stale staff struct" do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read"]))
    grant = insert(:staff_branch, staff: staff, branch: branch)
    stale = Access.fresh_staff(staff)

    assert Enum.any?(Branches.list_branch_for_staff(stale), &(&1.id == branch.id))
    Repo.delete!(grant)
    refute Enum.any?(Branches.list_branch_for_staff(stale), &(&1.id == branch.id))
  end

  test "franchise read does not grant branch writes" do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:error, :forbidden} = Access.authorize_all(staff, "branches.update", [branch.id])
  end
end
