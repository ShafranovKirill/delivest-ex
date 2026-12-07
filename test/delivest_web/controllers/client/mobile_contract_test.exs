defmodule DelivestWeb.Client.MobileContractTest do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory
  import Delivest.OrderFixtures
  import Phoenix.LiveViewTest

  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_push: 3, refute_push: 2]

  require Phoenix.ChannelTest

  alias Delivest.Delivery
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

  test "an active profile cannot reuse the other environment's hosts or push project", %{
    admin: admin,
    app: test_app
  } do
    attrs = %{
      @attrs
      | application_id: "ru.delivest.live",
        api_domain: " LOCALHOST. ",
        links_domain: "LOCALHOST.",
        push_project_id: " local-project "
    }

    assert {:error, rejected} = Registry.save(admin, "production", 0, attrs)

    assert Keyword.keys(rejected.errors) |> Enum.sort() ==
             [:api_domain, :links_domain, :push_project_id]

    assert Registry.get_registration("test") == test_app
    assert Registry.get_registration("production").app_id == nil

    assert {:ok, inactive} = Registry.save(admin, "production", 0, Map.put(attrs, :active, false))
    assert inactive.links_domain == "localhost"

    assert {:error, rejected} =
             Registry.save(admin, "production", inactive.registry_revision, %{active: true})

    assert Keyword.has_key?(rejected.errors, :links_domain)

    assert {:ok, live} =
             Registry.save(admin, "production", inactive.registry_revision, production_profile())

    assert Registry.asset_links("LOCALHOST.") == Registry.asset_links("localhost")
    assert [%{target: %{package_name: "ru.delivest.test"}}] = Registry.asset_links("localhost")

    assert [%{target: %{package_name: "ru.delivest.live"}}] =
             Registry.asset_links(live.links_domain)

    assert {:error, rejected} =
             Registry.save(admin, "test", test_app.registry_revision, %{
               links_domain: live.api_domain
             })

    assert Keyword.has_key?(rejected.errors, :links_domain)
  end

  test "the registration form identifies conflicts and keeps the existing profile active", %{
    admin: admin,
    app: test_app
  } do
    conn = init_test_session(local_conn(), %{"staff_id" => admin.id})
    {:ok, view, _} = live(conn, ~p"/staff/franchise/android")

    view
    |> form("#android-registration-form",
      application: %{
        brand: "Production",
        application_id: "ru.delivest.live",
        api_domain: "localhost",
        links_domain: "localhost",
        certificate_fingerprints: @fingerprint,
        push_project_id: "local-project"
      }
    )
    |> render_submit()

    assert has_element?(view, "#android-registration-form", "используется тестовым профилем")
    assert Registry.get_registration("production").app_id == nil
    assert [%{app_id: app_id}] = Registry.snapshot().applications
    assert app_id == test_app.app_id
  end

  test "an Android cash checkout rejects a changed delivery tariff before creating an order", %{
    app: app,
    admin: admin
  } do
    branch = insert(:branch, is_active: true)
    guest = insert(:client)
    product = insert_branch_product(branch.id, price: 500)
    {:ok, tokens} = Sessions.open(app, guest.id, Ecto.UUID.generate())

    assert {:ok, _settings} = Delivery.update_settings(admin, branch.id, %{"mode" => "zones"})

    assert {:ok, zone} =
             Delivery.create_zone(admin, branch.id, %{
               "type" => "Polygon",
               "coordinates" => [
                 [[37.0, 55.0], [38.0, 55.0], [38.0, 56.0], [37.0, 56.0], [37.0, 55.0]]
               ]
             })

    assert {:ok, _} =
             Delivery.update_zone(admin, branch.id, zone.id, %{
               "thresholds" => [%{"order_from" => 0, "price" => 150}]
             })

    identity_conn =
      local_conn()
      |> app_header(app, tokens.access_token)
      |> put_req_header("x-forwarded-for", "mobile-amount-#{System.unique_integer([:positive])}")

    conn = get(identity_conn, ~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]

    conn =
      conn
      |> reuse(identity_conn)
      |> post(~p"/client/cart/#{cart_id}/items/#{product.id}", %{quantity: 1})

    cart = json_response(conn, 200)["data"]
    checkout_conn = reuse(conn, identity_conn)

    assert {:ok, %{price: quoted_tariff}} = Delivery.quote(branch.id, {55.5, 37.5}, 500)

    assert {:ok, _} =
             Delivery.update_zone(admin, branch.id, zone.id, %{
               "thresholds" => [%{"order_from" => 0, "price" => 200}]
             })

    params = %{
      branch_id: branch.id,
      cart_id: cart_id,
      cart_revision: cart["revision"],
      expected_total: 500,
      confirmed_payment_total: 500 + quoted_tariff,
      fulfillment_type: "delivery",
      payment_method: "cash",
      address: %{street: "Ленина", house: "1", latitude: 55.5, longitude: 37.5}
    }

    key = Ecto.UUID.generate()

    assert %{"error" => "payment_amount_changed"} =
             checkout_conn
             |> put_req_header("idempotency-key", key)
             |> post(~p"/client/orders", params)
             |> contract_json_response(422)

    assert recover_checkout(app, tokens, branch.id, key).status == 404
    refute Repo.get_by(Order, cart_id: cart_id)

    assert %{"data" => %{"id" => order_id, "total_amount" => 700, "delivery_amount" => 200}} =
             checkout_conn
             |> put_req_header("idempotency-key", Ecto.UUID.generate())
             |> post(~p"/client/orders", %{params | confirmed_payment_total: 700})
             |> json_response(200)

    assert Repo.get_by!(Order, cart_id: cart_id).id == order_id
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

  test "checkout recovery resolves the exact Android app, owner, branch and key", %{
    app: app,
    admin: admin
  } do
    guest = insert(:client)
    other = insert(:client)
    branch = insert(:branch, is_active: true)
    other_branch = insert(:branch, is_active: true)
    {:ok, tokens} = Sessions.open(app, guest.id, Ecto.UUID.generate())
    {:ok, another_device} = Sessions.open(app, guest.id, Ecto.UUID.generate())
    {:ok, other_tokens} = Sessions.open(app, other.id, Ecto.UUID.generate())

    assert {:ok, other_app} =
             Registry.save(admin, "production", 0, production_profile())

    {:ok, other_app_tokens} = Sessions.open(other_app, guest.id, Ecto.UUID.generate())

    identity_conn =
      local_conn()
      |> app_header(app, tokens.access_token)
      |> put_req_header(
        "x-forwarded-for",
        "mobile-recovery-#{System.unique_integer([:positive])}"
      )

    key = Ecto.UUID.generate()
    {first, request} = create_recovery_order(identity_conn, branch, key)
    {second_branch, _} = create_recovery_order(identity_conn, other_branch, key)
    {latest, _} = create_recovery_order(identity_conn, branch, Ecto.UUID.generate())
    refute latest == first
    refute second_branch == first

    conflict =
      identity_conn
      |> put_req_header("idempotency-key", key)
      |> post(~p"/client/orders", Map.put(request, "comment", "Different body"))

    assert %{"error" => "idempotency_conflict"} = json_response(conflict, 409)

    before_recovery = Repo.aggregate(Order, :count)

    response = recover_checkout(app, another_device, branch.id, key)
    assert %{"data" => %{"id" => ^first}} = json_response(response, 200)
    assert get_resp_header(response, "cache-control") == ["no-store"]

    assert %{"data" => %{"id" => ^second_branch}} =
             app |> recover_checkout(tokens, other_branch.id, key) |> json_response(200)

    missing = %{"error" => "order_not_found", "message" => "Order not found"}

    assert ^missing = app |> recover_checkout(other_tokens, branch.id, key) |> json_response(404)

    assert ^missing =
             other_app |> recover_checkout(other_app_tokens, branch.id, key) |> json_response(404)

    assert ^missing =
             app |> recover_checkout(tokens, Ecto.UUID.generate(), key) |> json_response(404)

    assert ^missing =
             app
             |> recover_checkout(tokens, branch.id, Ecto.UUID.generate())
             |> json_response(404)

    assert ^missing = app |> recover_checkout(tokens, "invalid", key) |> json_response(404)
    assert ^missing = app |> recover_checkout(tokens, branch.id, "invalid") |> json_response(404)

    %{access_token: web_access} = ClientToken.issue(guest.id)

    assert ^missing =
             local_conn()
             |> put_req_header("authorization", "Bearer " <> web_access)
             |> put_req_header("idempotency-key", key)
             |> get(~p"/client/orders/recovery?branch_id=#{branch.id}")
             |> json_response(404)

    assert {:ok, :ok} = Sessions.logout(app, another_device.refresh_token)

    assert %{"error" => "unauthorized"} =
             app |> recover_checkout(another_device, branch.id, key) |> json_response(401)

    assert Repo.aggregate(Order, :count) == before_recovery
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
      assert first["data"]["address"] == nil

      assert %{"formatted" => nil, "latitude" => nil, "longitude" => nil} =
               replay["data"]["address"]

      assert Map.delete(replay["data"], "address") == Map.delete(first["data"], "address")

      total = cart["total_amount"]
      branch_id = branch.id

      assert %{
               "data" => %{
                 "cart_id" => ^cart_id,
                 "branch_id" => ^branch_id,
                 "status" => "created",
                 "fulfillment_type" => "pickup",
                 "payment_method" => "cash",
                 "awaiting_payment" => false,
                 "total_amount" => ^total
               }
             } = first

      assert %Order{source: "app", checkout_platform: ^platform} =
               Repo.get!(Order, first["data"]["id"])
    end
  end

  defp local_conn, do: %{build_conn() | host: "localhost"}

  defp production_profile do
    previous = Application.fetch_env(:delivest, :client_origin)
    Application.put_env(:delivest, :client_origin, "https://live.example.test")

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:delivest, :client_origin, value)
        :error -> Application.delete_env(:delivest, :client_origin)
      end
    end)

    %{
      @attrs
      | application_id: "ru.delivest.live",
        api_domain: "live.example.test",
        links_domain: "live.example.test",
        push_project_id: "live-project"
    }
    |> Map.put(:active, true)
  end

  defp create_recovery_order(identity_conn, branch, key) do
    product = insert_branch_product(branch.id, price: 500)
    conn = get(identity_conn, ~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]

    conn =
      conn
      |> reuse(identity_conn)
      |> post(~p"/client/cart/#{cart_id}/items/#{product.id}", %{quantity: 1})

    cart = json_response(conn, 200)["data"]

    request = %{
      "cart_id" => cart_id,
      "branch_id" => branch.id,
      "fulfillment_type" => "pickup",
      "payment_method" => "cash",
      "cart_revision" => cart["revision"],
      "expected_total" => cart["total_amount"]
    }

    assert %{"data" => %{"id" => id}} =
             conn
             |> reuse(identity_conn)
             |> put_req_header("idempotency-key", key)
             |> post(~p"/client/orders", request)
             |> json_response(200)

    {id, request}
  end

  defp recover_checkout(app, tokens, branch_id, key) do
    %{local_conn() | host: app.api_domain}
    |> app_header(app, tokens.access_token)
    |> put_req_header("idempotency-key", key)
    |> get(~p"/client/orders/recovery?branch_id=#{branch_id}")
  end

  defp reuse(conn, identity_conn) do
    Enum.reduce(identity_conn.req_headers, recycle(conn), fn
      {name, value}, conn
      when name in ["authorization", "x-delivest-app-id", "x-forwarded-for"] ->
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
