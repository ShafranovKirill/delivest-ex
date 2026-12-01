defmodule DelivestWeb.Client.MobileContractTest do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory
  import Delivest.OrderFixtures

  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_push: 3, refute_push: 2]

  require Phoenix.ChannelTest

  alias Delivest.Mobile.{Devices, Registry, Sessions}
  alias Delivest.Oms.{Order, Orders}
  alias Delivest.Repo
  alias DelivestWeb.{ClientSocket, ClientToken}

  @fingerprint List.duplicate("AB", 32) |> Enum.join(":")
  @attrs %{
    application_id: "ru.delivest.test",
    brand: "Android Test",
    api_domain: "localhost",
    links_domain: "localhost",
    certificate_fingerprints: [@fingerprint],
    push_project_id: "local-project"
  }

  setup do
    admin = insert(:staff, role: build(:role, permissions: ["admin"]))
    assert {:ok, app} = Registry.save(admin, "test", 0, @attrs)
    %{app: app, admin: admin}
  end

  test "registration is versioned, permission checked and published with one host", %{
    app: app,
    admin: admin
  } do
    assert %{registry_revision: 1, applications: [%{app_id: id}]} = Registry.snapshot()
    assert id == app.app_id
    assert {:error, :stale} = Registry.save(admin, "test", 0, %{brand: "Changed"})
    assert {:error, :forbidden} = Registry.save(insert(:staff), "test", 1, %{brand: "Changed"})

    assert [
             %{
               "target" => %{
                 "package_name" => "ru.delivest.test",
                 "sha256_cert_fingerprints" => [@fingerprint]
               }
             }
           ] =
             local_conn() |> get("/.well-known/assetlinks.json") |> json_response(200)

    assert [] =
             build_conn(:get, "http://untrusted.example/.well-known/assetlinks.json")
             |> get("/.well-known/assetlinks.json")
             |> json_response(200)

    assert {:ok, _app} = Registry.save(admin, "test", 1, %{active: false})
    assert %{registry_revision: 2, applications: []} = Registry.snapshot()
  end

  test "capabilities preserve the web response and select only the registered Android host", %{
    app: app
  } do
    web = local_conn() |> get(~p"/client/capabilities") |> json_response(200)
    refute Map.has_key?(web, "android")

    android =
      local_conn() |> app_header(app) |> get(~p"/client/capabilities") |> json_response(200)

    assert Map.drop(android, ["android"]) == web

    assert %{"app_id" => id, "device_sessions" => true, "rustore_push" => false} =
             android["android"]

    assert id == app.app_id
  end

  test "rotation replay and logout are scoped to one device", %{app: app} do
    client = insert(:client)
    install_a = Ecto.UUID.generate()
    install_b = Ecto.UUID.generate()
    {:ok, a} = Sessions.open(app, client.id, install_a)
    {:ok, b} = Sessions.open(app, client.id, install_b)
    rotation_id = Ecto.UUID.generate()

    rotate = fn rotation ->
      local_conn()
      |> app_header(app)
      |> post(~p"/client/mobile/auth/refresh", %{
        refresh_token: a.refresh_token,
        rotation_id: rotation
      })
    end

    rotated = json_response(rotate.(rotation_id), 200)["data"]

    assert json_response(rotate.(rotation_id), 200)["data"]["refresh_token"] ==
             rotated["refresh_token"]

    assert json_response(rotate.(Ecto.UUID.generate()), 401)

    assert response(
             local_conn()
             |> app_header(app)
             |> post(~p"/client/mobile/auth/logout", %{refresh_token: rotated["refresh_token"]}),
             204
           ) == ""

    assert response(
             local_conn()
             |> app_header(app)
             |> post(~p"/client/mobile/auth/logout", %{refresh_token: rotated["refresh_token"]}),
             204
           ) == ""

    assert local_conn()
           |> app_header(app, a.access_token)
           |> get(~p"/client/me")
           |> json_response(401)

    assert local_conn()
           |> app_header(app, b.access_token)
           |> get(~p"/client/me")
           |> json_response(200)
  end

  test "rotated or transferred token stops addressing the old session", %{app: app} do
    client = insert(:client)
    other = insert(:client)
    installation = Ecto.UUID.generate()
    {:ok, tokens} = Sessions.open(app, client.id, installation)

    assert response(
             local_conn()
             |> app_header(app, tokens.access_token)
             |> put(~p"/client/mobile/devices/#{installation}", %{
               push_token: "before",
               allowed: true
             }),
             204
           ) == ""

    assert {:ok, _, session} = Sessions.authenticate(app, tokens.access_token)
    assert [%{push_token: "before"}] = Devices.for_client(client.id)
    assert {:ok, _} = Devices.put(session, "after", true)
    assert [%{push_token: "after"}] = Devices.for_client(client.id)

    assert {:ok, other_tokens} = Sessions.open(app, other.id, installation)
    assert {:ok, _, other_session} = Sessions.authenticate(app, other_tokens.access_token)
    assert {:ok, _} = Devices.put(other_session, "after", true)
    assert [] = Devices.for_client(client.id)
    assert [%{push_token: "after"}] = Devices.for_client(other.id)
    assert {:error, :unauthorized} = Sessions.authenticate(app, tokens.access_token)
  end

  test "the Android orders socket is private and stops delivering on device logout", %{app: app} do
    guest = insert(:client)
    other = insert(:client)
    branch = insert(:branch, is_active: true)
    installation = Ecto.UUID.generate()
    {:ok, tokens} = Sessions.open(app, guest.id, installation)

    assert local_conn() |> app_header(app) |> get(~p"/client/socket_token") |> response(401)

    response =
      local_conn() |> app_header(app, tokens.access_token) |> get(~p"/client/socket_token")

    assert get_resp_header(response, "cache-control") == ["no-store"]
    assert %{"data" => %{"token" => token}} = json_response(response, 200)
    assert {:error, _} = ClientToken.verify_socket(token)

    assert {:ok, %{app_id: app_id, client_id: client_id, installation_id: ^installation}} =
             ClientToken.verify_mobile_order_socket(token)

    assert app_id == app.app_id
    assert client_id == guest.id

    assert {:ok, socket} = Phoenix.ChannelTest.connect(ClientSocket, %{"token" => token})

    assert {:error, %{code: "forbidden"}} =
             subscribe_and_join(socket, "auth:#{Ecto.UUID.generate()}", %{})

    assert {:error, %{code: "forbidden"}} =
             subscribe_and_join(socket, "storefront:#{branch.id}", %{})

    assert {:ok, _, orders_socket} = subscribe_and_join(socket, "orders", %{})

    foreign_order =
      branch.id
      |> order_fixture()
      |> Ecto.Changeset.change(client_id: other.id)
      |> Repo.update!()

    assert {:ok, _} = Orders.advance_order(foreign_order, :ready, :system)
    refute_push "order", _

    order =
      branch.id
      |> order_fixture()
      |> Ecto.Changeset.change(client_id: guest.id)
      |> Repo.update!()

    assert {:ok, ready} = Orders.advance_order(order, :ready, :system)
    assert_push "order", %{order: %{id: id, status: :ready}}, 1_000
    assert id == order.id

    monitor = Process.monitor(orders_socket.channel_pid)
    assert {:ok, :ok} = Sessions.logout(app, tokens.refresh_token)
    assert :error = Phoenix.ChannelTest.connect(ClientSocket, %{"token" => token})

    assert {:error, %{code: "unauthorized"}} = subscribe_and_join(socket, "orders", %{})

    assert {:ok, _} = Orders.advance_order(ready, :completed, :system)
    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 1_000
    refute_push "order", _
  end

  test "Android promotion is priced on device, consumed on checkout and excluded from web", %{
    app: app
  } do
    branch = insert(:branch, is_active: true)
    product = insert_branch_product(branch.id, price: 500)
    insert_promotion(branch.id, rules: "when order_channel in (android) then discount 10%")
    guest = insert(:client)
    {:ok, native} = Sessions.open(app, guest.id, Ecto.UUID.generate())

    for platform <- [:android, :android, :web] do
      conn =
        if platform == :android do
          app_header(local_conn(), app, native.access_token)
        else
          %{access_token: access} = DelivestWeb.ClientToken.issue(guest.id)
          put_req_header(local_conn(), "authorization", "Bearer " <> access)
        end

      identity_conn = conn
      conn = get(conn, ~p"/client/cart?branch_id=#{branch.id}")
      cart_id = json_response(conn, 200)["data"]["id"]

      conn =
        post(reuse(conn, identity_conn), ~p"/client/cart/#{cart_id}/items/#{product.id}", %{
          quantity: 1
        })

      cart = json_response(conn, 200)["data"]
      assert cart["total_amount"] == if(platform == :android, do: 450, else: 500)
      key = Ecto.UUID.generate()

      params = %{
        cart_id: cart_id,
        branch_id: branch.id,
        fulfillment_type: "pickup",
        payment_method: "cash",
        cart_revision: cart["revision"],
        expected_total: cart["total_amount"]
      }

      conn = conn |> reuse(identity_conn) |> put_req_header("idempotency-key", key)
      first = conn |> post(~p"/client/orders", params) |> json_response(200)
      replay = conn |> post(~p"/client/orders", params) |> json_response(200)
      assert replay["data"]["id"] == first["data"]["id"]

      assert %Order{source: "app", checkout_platform: ^platform} =
               Repo.get!(Order, first["data"]["id"])
    end
  end

  defp local_conn, do: %{build_conn() | host: "localhost"}

  defp reuse(conn, identity_conn) do
    Enum.reduce(identity_conn.req_headers, recycle(conn), fn
      {name, value}, conn when name in ["authorization", "x-delivest-app-id"] ->
        put_req_header(conn, name, value)

      _, conn ->
        conn
    end)
  end

  defp app_header(conn, app, access \\ nil) do
    conn = put_req_header(conn, "x-delivest-app-id", app.app_id)
    if access, do: put_req_header(conn, "authorization", "Bearer " <> access), else: conn
  end
end
