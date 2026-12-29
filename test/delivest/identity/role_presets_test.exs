defmodule Delivest.Identity.RolePresetsTest do
  use Delivest.DataCase, async: false

  alias Delivest.Identity.{Definitions, RolePresets}

  test "presets are created once and only the admin role is full access" do
    assert Enum.all?(RolePresets.seed(), &match?({:created, _}, &1))
    assert Enum.all?(RolePresets.seed(), &match?({:exists, _}, &1))

    assert %{permissions: ["admin"]} = RolePresets.admin_role()

    for %{permissions: permissions} <- tl(RolePresets.all()) do
      assert permissions -- Definitions.grantable() == []
    end
  end

  test "only future franchise manager presets include franchise viewing" do
    manager = Enum.find(RolePresets.all(), &(&1.name == "Управляющий франшизой"))
    assert "franchise.read" in manager.permissions

    for preset <- RolePresets.all(), preset.name not in [manager.name, "Администратор"] do
      refute "franchise.read" in preset.permissions
    end
  end
end
