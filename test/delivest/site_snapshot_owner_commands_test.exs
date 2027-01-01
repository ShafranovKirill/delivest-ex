defmodule Delivest.SiteSnapshotOwnerCommandsTest do
  use ExUnit.Case, async: true

  test "snapshot write commands require the import transaction" do
    assert_raise ArgumentError, fn ->
      Delivest.Media.snapshot_put_file(%{"is_private" => false}, "key")
    end

    assert_raise ArgumentError, fn ->
      Delivest.Delivery.snapshot_put_settings(Ecto.UUID.generate(), %{})
    end

    assert_raise ArgumentError, fn ->
      Delivest.Delivery.snapshot_put_zone(
        Ecto.UUID.generate(),
        Ecto.UUID.generate(),
        %{},
        nil,
        nil
      )
    end

    assert_raise ArgumentError, fn ->
      Delivest.Franchise.snapshot_put_settings(%{}, %{})
    end

    assert_raise ArgumentError, fn ->
      Delivest.Franchise.snapshot_put_document(:privacy_policy, "body")
    end

    assert_raise ArgumentError, fn ->
      Delivest.Identity.snapshot_put_branch_info(Ecto.UUID.generate(), %{})
    end

    assert_raise ArgumentError, fn ->
      Delivest.Identity.snapshot_save_branch(
        Ecto.Changeset.change(%Delivest.Identity.Branch{}, name: "Snapshot")
      )
    end

    assert_raise ArgumentError, fn ->
      Delivest.Integrations.snapshot_put_global_integration("dadata", %{})
    end
  end
end
