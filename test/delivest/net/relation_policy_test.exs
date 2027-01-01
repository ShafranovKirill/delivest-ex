defmodule Delivest.Net.RelationPolicyTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  alias Delivest.Net.RelationPolicy
  alias Delivest.Repo

  test "orphan attachment requires current admin permission" do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:error, :forbidden} =
             RelationPolicy.authorize(Repo, staff, %{type: :product}, [], branch.id, nil)

    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    assert :ok = RelationPolicy.authorize(Repo, admin, %{type: :product}, [], branch.id, nil)
  end

  test "creator permission is checked against freshly loaded grants" do
    branch = insert(:branch)
    role = insert(:role, permissions: ["products.create"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)
    creator = make_ref()

    assert :ok = RelationPolicy.authorize(Repo, staff, %{type: :product}, [], branch.id, creator)

    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} =
             RelationPolicy.authorize(Repo, staff, %{type: :product}, [], branch.id, creator)
  end

  test "every existing owner needs permission and unknown types fail closed" do
    branch = insert(:branch)
    other = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:error, :forbidden} =
             RelationPolicy.authorize(Repo, staff, %{type: :product}, [other.id], branch.id, nil)

    assert {:error, :forbidden} =
             RelationPolicy.authorize(Repo, staff, %{type: :unknown}, [branch.id], branch.id, nil)
  end
end
