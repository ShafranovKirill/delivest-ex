defmodule Delivest.Identity.CustomersTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Identity
  alias Delivest.Repo

  test "stale staff role cannot list, search, or open a customer" do
    role = insert(:role, permissions: ["clients.read"])
    staff = insert(:staff, role: role)
    client = insert(:client, phone: "+79990000101")

    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} = Identity.list_clients(staff)
    assert {:error, :forbidden} = Identity.search_clients(staff, client.phone)
    assert {:error, :forbidden} = Identity.get_client(staff, client.id)
  end

  test "revoked create permission and deleted staff deny a customer command" do
    role = insert(:role, permissions: ["clients.create"])
    staff = insert(:staff, role: role)
    attrs = %{"phone" => "+79990000102"}

    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()
    assert {:error, :forbidden} = Identity.create_client(attrs, staff)

    staff |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second)) |> Repo.update!()
    assert {:error, :forbidden} = Identity.create_client(attrs, staff)
  end

  test "revoked update and delete permissions deny commands on a stale client" do
    role = insert(:role, permissions: ["clients.update", "clients.delete"])
    staff = insert(:staff, role: role)
    client = insert(:client, phone: "+79990000103")

    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} = Identity.update_client(staff, client, %{"name" => "Denied"})
    assert {:error, :forbidden} = Identity.soft_delete_client(staff, client)
    assert Repo.get!(Delivest.Identity.Client, client.id).deleted_at == nil
  end

  test "a stale profile cannot update or delete an already deleted customer" do
    staff =
      insert(:staff,
        role: insert(:role, permissions: ["clients.update", "clients.delete"])
      )

    client = insert(:client, phone: "+79990000106")

    client
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
    |> Repo.update!()

    assert {:error, :forbidden} = Identity.update_client(staff, client, %{"name" => "Stale"})
    assert {:error, :forbidden} = Identity.soft_delete_client(staff, client)
    assert Repo.get!(Delivest.Identity.Client, client.id).name != "Stale"
  end

  test "malformed customer and foreign address IDs do not expose records" do
    staff = insert(:staff, role: insert(:role, permissions: ["clients.read"]))
    owner = insert(:client, phone: "+79990000104")
    stranger = insert(:client, phone: "+79990000105")
    {:ok, address} = Identity.create_client_address(owner.id, %{street: "Main"})

    assert {:error, :not_found} = Identity.get_client(staff, "invalid-id")
    assert {:error, :not_found} = Identity.get_client_address(stranger.id, address.id)
  end
end
