defmodule Delivest.Net.ModifierPhotosTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Net.{Modifier, ModifierGroup, Modifiers}
  alias Delivest.Repo

  setup do
    Delivest.S3Stub.record(self())
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    group = Repo.insert!(%ModifierGroup{name: "Добавки", min: 0, max: 3})
    modifier = Repo.insert!(%Modifier{group_id: group.id, name: "Джем", price: 5_000})
    %{admin: admin, modifier: modifier}
  end

  test "a photo is stored, replaces the previous one and can be removed", %{
    admin: admin,
    modifier: modifier
  } do
    assert {:ok, %{photo_key: "modifiers/" <> _ = key} = modifier} =
             Modifiers.put_photo(admin, modifier, Delivest.S3Stub.png(900, 700))

    assert_received {:s3, "PUT", "/delivest/" <> ^key, _body}
    assert Modifiers.photo_url(modifier) =~ key

    assert {:ok, %{photo_key: new_key}} =
             Modifiers.put_photo(admin, modifier, Delivest.S3Stub.png(500, 500))

    assert new_key != key
    assert_received {:s3, "DELETE", "/delivest/" <> ^key, _body}

    assert {:ok, %{photo_key: nil} = cleared} =
             Modifiers.remove_photo(admin, Modifiers.get_modifier(modifier.id))

    assert Modifiers.photo_url(cleared) == nil
  end

  test "a stale modifier follows its current group for price, photo and delete writes", %{
    admin: admin,
    modifier: stale
  } do
    original_branch = insert(:branch)
    current_branch = insert(:branch)
    original_product = insert_branch_product(original_branch.id)
    current_product = insert_branch_product(current_branch.id)
    current_group = Repo.insert!(%ModifierGroup{name: "Current group"})

    assert {:ok, _} = Modifiers.attach(admin, original_product.id, [stale.group_id])
    assert {:ok, _} = Modifiers.attach(admin, current_product.id, [current_group.id])
    assert {:ok, _} = Modifiers.save_modifier(admin, stale, %{group_id: current_group.id})

    original_version = Repo.reload!(original_branch).catalog_version
    current_version = Repo.reload!(current_branch).catalog_version
    group_id = current_group.id

    assert {:ok, %Modifier{group_id: ^group_id, price: 6000}} =
             Modifiers.save_modifier(admin, stale, %{group_id: stale.group_id, price: 6000})

    assert Repo.reload!(current_branch).catalog_version == current_version + 1
    assert Repo.reload!(original_branch).catalog_version == original_version

    image = Delivest.S3Stub.png(200, 200)

    assert {:ok, %Modifier{group_id: ^group_id, photo_key: key}} =
             Modifiers.put_photo(admin, stale, image)

    assert Repo.reload!(current_branch).catalog_version == current_version + 2

    assert {:ok, %Modifier{group_id: ^group_id, photo_key: new_key}} =
             Modifiers.put_photo(admin, stale, image)

    assert new_key != key
    assert_received {:s3, "DELETE", "/delivest/" <> ^key, _body}
    assert Repo.reload!(current_branch).catalog_version == current_version + 3

    assert {:ok, %Modifier{group_id: ^group_id, photo_key: nil}} =
             Modifiers.remove_photo(admin, stale)

    assert_received {:s3, "DELETE", "/delivest/" <> ^new_key, _body}
    assert Repo.reload!(current_branch).catalog_version == current_version + 4

    assert {:ok, %Modifier{group_id: ^group_id}} = Modifiers.delete_modifier(admin, stale)
    assert Repo.reload!(current_branch).catalog_version == current_version + 5
    assert Repo.reload!(original_branch).catalog_version == original_version
  end

  test "garbage is not a photo", %{admin: admin, modifier: modifier} do
    assert {:error, :invalid_image} = Modifiers.put_photo(admin, modifier, "not an image")
    refute_received {:s3, "PUT", _, _}
  end
end
