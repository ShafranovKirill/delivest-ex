defmodule Delivest.Identity.FranchisePermissionTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  alias Delivest.Identity
  alias Delivest.Identity.{Definitions, Role}

  test "franchise viewing is an independent grantable permission" do
    assert "franchise.read" in Definitions.grantable()

    assert {:ok, _} =
             Role.changeset(%Role{}, %{name: "Viewer", permissions: ["franchise.read"]})
             |> Ecto.Changeset.apply_action(:insert)

    viewer = build(:staff, role: build(:role, permissions: ["franchise.read"]))

    legacy =
      build(:staff,
        role: build(:role, permissions: ["statistics.network", "statistics.read", "finance.read"])
      )

    admin = build(:staff, role: build(:role, permissions: ["admin"]))

    assert Identity.can_view_franchise?(viewer)
    refute Identity.can?(viewer, "statistics.read")
    refute Identity.can?(viewer, "finance.read")
    refute Identity.can_view_franchise?(legacy)
    assert Identity.can_view_franchise?(admin)
    refute Identity.can_view_franchise?(nil)
  end

  test "a role manager cannot delegate franchise viewing without holding it" do
    manager = build(:staff, role: build(:role, permissions: ["roles.create", "roles.read"]))
    refute Identity.grants_permissions?(manager, ["franchise.read"])

    granted = build(:staff, role: build(:role, permissions: ["roles.create", "franchise.read"]))
    assert Identity.grants_permissions?(granted, ["franchise.read"])
  end
end
