defmodule DelivestWeb.Client.OrderControllerTest do
  # The epoch restore test updates a shared singleton inside its sandbox transaction.
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.Frontpad
  alias Delivest.Media
  alias Delivest.Oms.{Order, OrderItem, OrderItemModifier}
  alias Delivest.OrderFixtures
  alias Delivest.Repo
  alias DelivestWeb.ClientToken

  setup %{conn: conn} do
    Cachex.clear(:franchise_cache)
    branch = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{frontpad: %Frontpad.Settings{api_key: "super-secret-key"}}
    })

    product = insert_branch_product(branch.id, price: 300)

    client_ip = "client-#{System.unique_integer([:positive])}"
    conn = put_req_header(conn, "x-forwarded-for", "spoofed, #{client_ip}")

    %{conn: conn, branch: branch, product: product}
  end

  defp start_session(conn, branch) do
    conn = post(conn, ~p"/client/branches/#{branch.id}/select")
    assert json_response(conn, 200)
    recycle_with_headers(conn)
  end

  defp cart_with_product(conn, branch, product) do
    conn = get(conn, ~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]

    conn = post(recycle_with_headers(conn), ~p"/client/cart/#{cart_id}/items/#{product.id}")
    assert json_response(conn, 200)["data"]["total_amount"] == 300

    {recycle_with_headers(conn), cart_id}
  end

  defp recycle_with_headers(conn) do
    forwarded = get_req_header(conn, "x-forwarded-for")

    conn
    |> recycle()
    |> put_req_header("x-forwarded-for", Enum.join(forwarded, ","))
  end

  defp order_params(branch, cart_id, extra \\ %{}) do
    Map.merge(
      %{
        "cart_id" => cart_id,
        "branch_id" => branch.id,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash",
        "customer_phone" => "+79990001122",
        "customer_name" => "Иван"
      },
      extra
    )
  end

  defp keyed(conn, key), do: put_req_header(conn, "idempotency-key", key)

  test "public cutlery count is ignored when disabled and accepts zero when enabled", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    params = order_params(branch, cart_id, %{"persons" => 5})
    first = conn |> post(~p"/client/orders", params) |> json_response(200)
    assert first["data"]["persons"] == nil

    assert {:ok, _} = Delivest.Franchise.SettingsStore.save(%{cutlery_enabled: true})
    {conn, cart_id} = cart_with_product(recycle_with_headers(conn), branch, product)

    zero =
      conn
      |> post(~p"/client/orders", order_params(branch, cart_id, %{"persons" => 0}))
      |> json_response(200)

    assert zero["data"]["persons"] == 0
  end

  test "keyed retry survives a cutlery setting change", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    params = order_params(branch, cart_id, %{"persons" => 3})
    key = Ecto.UUID.generate()
    first = conn |> keyed(key) |> post(~p"/client/orders", params) |> json_response(200)
    assert first["data"]["persons"] == nil

    assert {:ok, _} = Delivest.Franchise.SettingsStore.save(%{cutlery_enabled: true})

    replay =
      conn
      |> recycle_with_headers()
      |> keyed(key)
      |> post(~p"/client/orders", params)
      |> json_response(200)

    assert replay["data"]["id"] == first["data"]["id"]
    assert replay["data"]["persons"] == nil
  end

  test "checkout saves a fixed or calculated ready estimate for immediate pickup", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    fixed = conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(200)
    fixed_ready = DateTime.from_iso8601(fixed["data"]["estimated_ready_at"]) |> elem(1)
    fixed_created = DateTime.from_iso8601(fixed["data"]["inserted_at"]) |> elem(1)
    assert DateTime.diff(fixed_ready, fixed_created, :minute) in 29..31
    assert fixed["data"]["estimated_delivery_at"] == nil

    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} =
             Delivest.Oms.OrderTiming.update(staff, branch.id, %{
               mode: "calculated",
               kitchen_minutes: "25",
               packing_minutes: "3"
             })

    {conn, cart_id} = cart_with_product(conn, branch, product)

    calculated =
      conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(200)

    ready = DateTime.from_iso8601(calculated["data"]["estimated_ready_at"]) |> elem(1)
    created = DateTime.from_iso8601(calculated["data"]["inserted_at"]) |> elem(1)
    assert DateTime.diff(ready, created, :minute) in 27..29
    assert calculated["data"]["estimated_delivery_at"] == nil
  end

  test "calculated cart preview and checkout ETA agree for several portions", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} =
             Delivest.Oms.OrderTiming.update(staff, branch.id, %{
               mode: "calculated",
               kitchen_minutes: "30",
               product_minutes: %{product.id => "30"}
             })

    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    conn =
      Enum.reduce(1..4, conn, fn _, conn ->
        post(conn, ~p"/client/cart/#{cart_id}/items/#{product.id}")
        |> recycle_with_headers()
      end)

    preview = conn |> get(~p"/client/cart?branch_id=#{branch.id}") |> json_response(200)
    assert preview["data"]["prep_minutes"] == 42

    data =
      conn
      |> post(~p"/client/orders", order_params(branch, cart_id))
      |> json_response(200)
      |> Map.fetch!("data")

    ready = DateTime.from_iso8601(data["estimated_ready_at"]) |> elem(1)
    created = DateTime.from_iso8601(data["inserted_at"]) |> elem(1)
    assert DateTime.diff(ready, created, :minute) in 41..43
  end

  test "fixed delivery ETA is exactly the configured total", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} =
             Delivest.Oms.OrderTiming.update(staff, branch.id, %{fixed_delivery_minutes: "47"})

    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    params =
      order_params(branch, cart_id, %{
        "fulfillment_type" => "delivery",
        "address" => %{"street" => "Ленина", "house" => "1"}
      })

    data = conn |> post(~p"/client/orders", params) |> json_response(200) |> Map.fetch!("data")
    delivered = DateTime.from_iso8601(data["estimated_delivery_at"]) |> elem(1)
    created = DateTime.from_iso8601(data["inserted_at"]) |> elem(1)

    assert DateTime.diff(delivered, created, :minute) in 46..48
    assert data["estimated_ready_at"] == nil
  end

  test "a rejected preparation slot leaves the cart available for a new checkout", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    now = DateTime.utc_now(:second)
    too_soon = now |> DateTime.add(2, :minute) |> DateTime.to_iso8601()
    retry_at = now |> DateTime.add(3, :hour) |> DateTime.to_iso8601()

    rejection =
      conn
      |> keyed(Ecto.UUID.generate())
      |> post(~p"/client/orders", order_params(branch, cart_id, %{"cook_by" => too_soon}))

    assert %{"error" => "preorder_unavailable"} = json_response(rejection, 422)
    refute Repo.get_by(Order, cart_id: cart_id)

    retry =
      rejection
      |> recycle_with_headers()
      |> keyed(Ecto.UUID.generate())
      |> post(~p"/client/orders", order_params(branch, cart_id, %{"cook_by" => retry_at}))

    assert %{"data" => %{"id" => id}} = json_response(retry, 200)
    assert Repo.get!(Order, id).cook_by == DateTime.from_iso8601(retry_at) |> elem(1)
  end

  test "a delivery preorder uses the current road time for the quoted zone", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    branch_id = branch.id

    BranchInfo
    |> Repo.get_by!(branch_id: branch_id)
    |> BranchInfo.changeset(%{
      timing: %{mode: :calculated, kitchen_minutes: 25, travel_minutes: 35}
    })
    |> Repo.update!()

    Repo.insert!(%Delivest.Delivery.Settings{branch_id: branch_id, mode: :zones})

    %Delivest.Delivery.Zone{branch_id: branch_id, name: "Outer zone", delivery_minutes: 45}
    |> Delivest.Delivery.Zone.radius_changeset({55.5, 37.5}, 2)
    |> Repo.insert!()

    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    now = DateTime.utc_now(:second)

    params =
      order_params(branch, cart_id, %{
        "fulfillment_type" => "delivery",
        "address" => %{
          "street" => "Ленина",
          "house" => "1",
          "latitude" => 55.5,
          "longitude" => 37.5
        }
      })

    too_soon = DateTime.add(now, 65, :minute) |> DateTime.to_iso8601()
    accepted = DateTime.add(now, 72, :minute) |> DateTime.to_iso8601()

    rejected = post(conn, ~p"/client/orders", Map.put(params, "cook_by", too_soon))
    assert %{"error" => "preorder_unavailable"} = json_response(rejected, 422)
    refute Repo.get_by(Order, cart_id: cart_id)

    data =
      rejected
      |> recycle_with_headers()
      |> post(~p"/client/orders", Map.put(params, "cook_by", accepted))
      |> json_response(200)
      |> Map.fetch!("data")

    assert data["cook_by"] == accepted
    assert data["estimated_delivery_at"] == nil
    assert data["promised_delivery_at"] == nil
  end

  test "keyed retry returns the original order after cart detach and branch pause", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    key = Ecto.UUID.generate()
    params = order_params(branch, cart_id)

    first = conn |> keyed(key) |> post(~p"/client/orders", params) |> json_response(200)
    id = first["data"]["id"]
    assert {:ok, _, _} = DateTime.from_iso8601(first["data"]["inserted_at"])

    staff = insert(:staff, role: insert(:role, permissions: ["orders.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    {:ok, _status} = Delivest.Intake.pause(staff, branch, 10, "перерыв")

    assert %{"data" => %{"id" => ^id}} =
             conn
             |> recycle_with_headers()
             |> keyed(key)
             |> post(~p"/client/orders", params)
             |> json_response(200)

    assert Repo.aggregate(Order, :count) == 1
  end

  test "franchise maintenance rejects new public orders but preserves a keyed retry and order status",
       %{
         conn: conn,
         branch: branch,
         product: product
       } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    key = Ecto.UUID.generate()
    params = order_params(branch, cart_id)
    first = conn |> keyed(key) |> post(~p"/client/orders", params) |> json_response(200)
    id = first["data"]["id"]

    staff = insert(:staff, role: insert(:role, permissions: ["franchise.update"]))

    assert {:ok, _} =
             Delivest.Franchise.update_settings(staff, %{"maintenance_enabled" => "true"})

    assert %{"error" => "storefront_maintenance"} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders", params)
             |> json_response(503)

    assert %{"data" => %{"id" => ^id}} =
             conn
             |> recycle_with_headers()
             |> keyed(key)
             |> post(~p"/client/orders", params)
             |> json_response(200)

    assert %{"data" => %{"id" => ^id}} =
             conn |> recycle_with_headers() |> get(~p"/client/orders/#{id}") |> json_response(200)

    assert Repo.aggregate(Order, :count) == 1
  end

  test "branch maintenance rejects fresh public checkout and resumes after disabling", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} =
             Delivest.Identity.update_branch(staff, branch, %{}, %{"maintenance_enabled" => true})

    response = conn |> post(~p"/client/orders", order_params(branch, cart_id))
    assert get_resp_header(response, "retry-after") == ["60"]
    assert json_response(response, 503)["error"] == "storefront_maintenance"

    assert {:ok, _} =
             Delivest.Identity.update_branch(staff, branch, %{}, %{"maintenance_enabled" => false})

    assert %{"data" => %{"id" => _}} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders", order_params(branch, cart_id))
             |> json_response(200)
  end

  test "keyed retry with changed accepted payload conflicts, ignored fields do not", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    key = Ecto.UUID.generate()
    params = order_params(branch, cart_id)

    id =
      conn
      |> keyed(key)
      |> post(~p"/client/orders", params)
      |> json_response(200)
      |> get_in(["data", "id"])

    assert %{"data" => %{"id" => ^id}} =
             conn
             |> recycle_with_headers()
             |> keyed(key)
             |> post(~p"/client/orders", Map.put(params, "status", "completed"))
             |> json_response(200)

    assert %{"error" => "idempotency_conflict"} =
             conn
             |> recycle_with_headers()
             |> keyed(key)
             |> post(~p"/client/orders", Map.put(params, "comment", "другой"))
             |> json_response(409)

    assert Repo.aggregate(Order, :count) == 1
  end

  test "failed keyed attempt does not reserve the key", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    key = Ecto.UUID.generate()
    invalid = order_params(branch, cart_id, %{"customer_phone" => "123"})

    assert %{"error" => "validation_failed"} =
             conn |> keyed(key) |> post(~p"/client/orders", invalid) |> json_response(422)

    assert Repo.aggregate(Order, :count) == 0

    assert %{"data" => %{"id" => _}} =
             conn
             |> recycle_with_headers()
             |> keyed(key)
             |> post(~p"/client/orders", order_params(branch, cart_id))
             |> json_response(200)
  end

  test "invalid key and invalid branch fail without a server error", %{conn: conn} do
    assert %{"error" => "invalid_idempotency_key"} =
             conn |> keyed("bad-key") |> post(~p"/client/orders", %{}) |> json_response(422)

    assert %{"error" => "branch_not_found"} =
             conn
             |> keyed(Ecto.UUID.generate())
             |> post(~p"/client/orders", %{"branch_id" => "not-a-uuid"})
             |> json_response(422)

    assert %{"error" => "invalid_idempotency_key"} =
             conn
             |> keyed("1234567890123456")
             |> post(~p"/client/orders", %{})
             |> json_response(422)
  end

  test "OpenAPI declares the exact UUID request header" do
    operation = DelivestWeb.Client.Order.OrderController.open_api_operation(:create)

    assert Enum.any?(operation.parameters, fn parameter ->
             parameter.name == "Idempotency-Key" and parameter.in == :header and
               parameter.schema.format == :uuid
           end)
  end

  test "checkout rejects a changed cart revision even when the total stays equal", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    replacement = insert_branch_product(branch.id, price: 300)
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    old_revision =
      conn
      |> get(~p"/client/cart?branch_id=#{branch.id}")
      |> json_response(200)
      |> get_in(["data", "revision"])

    assert is_binary(old_revision)

    conn =
      conn |> recycle_with_headers() |> delete(~p"/client/cart/#{cart_id}/items/#{product.id}")

    changed =
      conn
      |> recycle_with_headers()
      |> post(~p"/client/cart/#{cart_id}/items/#{replacement.id}")
      |> json_response(200)

    assert changed["data"]["total_amount"] == 300
    refute changed["data"]["revision"] == old_revision

    params = order_params(branch, cart_id, %{"cart_revision" => old_revision})

    assert %{"error" => "cart_changed"} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders", params)
             |> json_response(409)

    assert Repo.aggregate(Order, :count) == 0

    assert %{"data" => %{"id" => _}} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders", %{
               params
               | "cart_revision" => changed["data"]["revision"]
             })
             |> json_response(200)
  end

  test "restored epoch invalidates an old revision even when catalog version is reused", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    old_revision =
      conn
      |> get(~p"/client/cart?branch_id=#{branch.id}")
      |> json_response(200)
      |> get_in(["data", "revision"])

    catalog_version = Repo.get!(Delivest.Identity.Branch, branch.id).catalog_version

    Repo.query!(
      "UPDATE storefront_epoch SET epoch = md5(random()::text || clock_timestamp()::text)"
    )

    product |> Ecto.Changeset.change(price: 500) |> Repo.update!()
    assert Repo.get!(Delivest.Identity.Branch, branch.id).catalog_version == catalog_version

    assert %{"error" => "cart_changed"} =
             conn
             |> recycle_with_headers()
             |> post(
               ~p"/client/orders",
               order_params(branch, cart_id, %{"cart_revision" => old_revision})
             )
             |> json_response(409)

    refreshed =
      conn
      |> recycle_with_headers()
      |> get(~p"/client/cart?branch_id=#{branch.id}")
      |> json_response(200)
      |> Map.fetch!("data")

    assert refreshed["total_amount"] == 500
    refute refreshed["revision"] == old_revision
  end

  test "branch payload does not expose CRM credentials", %{conn: conn, branch: branch} do
    body = conn |> post(~p"/client/branches/#{branch.id}/select") |> json_response(200)

    refute Map.has_key?(body["data"]["branch_info"], "crm")
    refute inspect(body) =~ "super-secret-key"
  end

  test "inactive branches cannot be selected", %{conn: conn} do
    inactive = insert(:branch, is_active: false)

    assert %{"error" => "branch_not_found"} =
             conn |> post(~p"/client/branches/#{inactive.id}/select") |> json_response(404)
  end

  test "a paused branch does not take client orders", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    staff = insert(:staff, role: insert(:role, permissions: ["orders.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    {:ok, _status} = Delivest.Intake.pause(staff, branch, 10, "нет курьеров")

    assert %{"error" => "branch_paused", "details" => %{"reason" => "нет курьеров"}} =
             conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(422)
  end

  test "a payment method turned off at the branch is refused", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    staff = insert(:staff, role: insert(:role, permissions: ["finance.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    {:ok, _branch} = Delivest.Identity.update_payments(staff, branch, %{"cash" => "false"})

    params = Map.put(order_params(branch, cart_id), "payment_method", "cash")

    assert %{"error" => "payment_method_disabled"} =
             conn |> post(~p"/client/orders", params) |> contract_json_response(422)
  end

  test "the customer cancels an unaccepted order once", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    data = conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(200)
    id = data["data"]["id"]
    conn = recycle_with_headers(conn)

    assert [%{"can_cancel" => true}] =
             conn |> get(~p"/client/orders/active") |> json_response(200) |> Map.fetch!("data")

    assert %{"data" => %{"status" => "cancelled"}} =
             conn |> post(~p"/client/orders/#{id}/cancel") |> json_response(200)

    order = Repo.get!(Order, id)
    assert order.cancel_reason == :client

    assert %{"error" => "order_not_cancellable"} =
             conn |> post(~p"/client/orders/#{id}/cancel") |> json_response(422)
  end

  test "branch cancellation setting controls the active order and cancellation endpoint", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    %{"data" => %{"id" => id}} =
      conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(200)

    conn = recycle_with_headers(conn)
    info = Repo.get_by!(BranchInfo, branch_id: branch.id)
    assert info.fulfillment.client_cancellation

    other = insert(:branch)
    Repo.insert!(%BranchInfo{branch_id: other.id})

    {:ok, _} =
      info
      |> BranchInfo.changeset(%{fulfillment: %{client_cancellation: false}})
      |> Repo.update()

    assert [%{"can_cancel" => false}] =
             conn |> get(~p"/client/orders/active") |> json_response(200) |> Map.fetch!("data")

    assert %{"error" => "order_not_cancellable"} =
             conn |> post(~p"/client/orders/#{id}/cancel") |> json_response(422)

    assert Repo.get_by!(BranchInfo, branch_id: other.id).fulfillment.client_cancellation

    {:ok, _} =
      Repo.get_by!(BranchInfo, branch_id: branch.id)
      |> BranchInfo.changeset(%{fulfillment: %{client_cancellation: true}})
      |> Repo.update()

    assert [%{"can_cancel" => true}] =
             conn |> get(~p"/client/orders/active") |> json_response(200) |> Map.fetch!("data")
  end

  test "someone else's order is not found when cancelled", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    data = conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(200)

    stranger =
      build_conn()
      |> put_req_header("x-forwarded-for", "stranger-#{System.unique_integer([:positive])}")

    stranger = start_session(stranger, branch)

    assert %{"error" => "order_not_found"} =
             stranger
             |> post(~p"/client/orders/#{data["data"]["id"]}/cancel")
             |> json_response(404)
  end

  test "a guest can reopen only their own order", %{conn: conn, branch: branch, product: product} do
    media =
      Repo.insert!(%Media.File{
        bucket: "delivest",
        key: "product/#{Ecto.UUID.generate()}.jpg",
        original_name: "pizza.jpg",
        mime_type: "image/jpeg",
        size: 100,
        context: :product,
        owner_id: product.id,
        is_private: false
      })

    Repo.update!(Ecto.Changeset.change(product, media_id: media.id))
    image_url = Media.thumb_url_from_file(media)
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    order = conn |> post(~p"/client/orders", order_params(branch, cart_id)) |> json_response(200)
    id = order["data"]["id"]
    assert [%{"image_url" => ^image_url}] = order["data"]["items"]

    item = Repo.get_by!(OrderItem, order_id: id)
    modifier_id = Ecto.UUID.generate()

    %{id: snapshot_id} =
      Repo.insert!(%OrderItemModifier{
        order_item_id: item.id,
        modifier_id: modifier_id,
        name: "Стандартный"
      })

    assert %{
             "data" => %{
               "id" => ^id,
               "total_amount" => 300,
               "items" => [
                 %{
                   "image_url" => ^image_url,
                   "modifiers" => [%{"id" => ^snapshot_id, "modifier_id" => ^modifier_id}]
                 }
               ],
               "inserted_at" => inserted_at
             }
           } =
             conn |> recycle_with_headers() |> get(~p"/client/orders/#{id}") |> json_response(200)

    assert {:ok, _, _} = DateTime.from_iso8601(inserted_at)

    stranger =
      build_conn()
      |> put_req_header("x-forwarded-for", "stranger-#{System.unique_integer([:positive])}")
      |> start_session(branch)

    assert %{"error" => "order_not_found"} =
             stranger |> get(~p"/client/orders/#{id}") |> json_response(404)

    assert %{"error" => "order_not_found"} =
             build_conn() |> get(~p"/client/orders/#{id}") |> json_response(404)
  end

  test "creates an order and ignores server-controlled fields", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    foreign_client = insert(:client)

    params =
      order_params(branch, cart_id, %{
        "status" => "completed",
        "deleted_at" => "2026-01-01T00:00:00Z",
        "staff_id" => Ecto.UUID.generate(),
        "client_id" => foreign_client.id,
        "total_amount" => 1
      })

    data = conn |> post(~p"/client/orders", params) |> json_response(200) |> Map.fetch!("data")

    order = Repo.get!(Order, data["id"])
    assert order.status == :created
    assert order.deleted_at == nil
    assert order.staff_id == nil
    assert order.total_amount == 300
    assert order.client_id != foreign_client.id
    assert data["customer_phone"] == "+79990001122"
  end

  test "does not rename an existing client from a public order", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    client = insert(:client, phone: "+79990001122", name: "Настоящее имя")

    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    conn
    |> post(~p"/client/orders", order_params(branch, cart_id, %{"customer_name" => "Хакер"}))
    |> json_response(200)

    assert Repo.reload!(client).name == "Настоящее имя"
  end

  test "a cart cannot be used from another session", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    owner = start_session(conn, branch)
    {_owner, cart_id} = cart_with_product(owner, branch, product)

    stranger = build_conn() |> put_req_header("x-forwarded-for", "198.51.100.7")

    assert %{"error" => "cart_not_found"} =
             stranger
             |> post(~p"/client/cart/#{cart_id}/items/#{product.id}")
             |> json_response(404)

    assert %{"error" => "cart_not_found"} =
             stranger |> delete(~p"/client/cart/#{cart_id}/clear") |> json_response(404)

    assert %{"error" => "cart_not_found"} =
             stranger
             |> post(~p"/client/orders", order_params(branch, cart_id))
             |> json_response(422)
  end

  test "the same cart cannot be ordered twice", %{conn: conn, branch: branch, product: product} do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    first = post(conn, ~p"/client/orders", order_params(branch, cart_id))
    assert json_response(first, 200)

    second = post(recycle_with_headers(first), ~p"/client/orders", order_params(branch, cart_id))
    assert %{"error" => "cart_not_found"} = json_response(second, 422)

    assert Repo.aggregate(Order, :count) == 1
  end

  test "validation errors come back with field details", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    body =
      conn
      |> post(~p"/client/orders", order_params(branch, cart_id, %{"customer_phone" => "123"}))
      |> contract_json_response(422)

    assert %{"error" => "validation_failed", "details" => %{"customer_phone" => [message]}} = body
    assert is_binary(message)
  end

  test "blocked clients cannot order", %{conn: conn, branch: branch, product: product} do
    insert(:client, phone: "+79990001122", status: :blocked)
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)

    body =
      conn
      |> post(~p"/client/orders", order_params(branch, cart_id))
      |> json_response(422)

    assert body["error"] == "client_blocked"
  end

  describe "active orders" do
    test "all scope pages old active orders without changing the web response", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)
      conn = post(conn, ~p"/client/orders", order_params(branch, cart_id))
      order = Repo.get!(Order, json_response(conn, 200)["data"]["id"])
      stale = DateTime.add(DateTime.utc_now(:second), -8, :hour)
      order |> Ecto.Changeset.change(inserted_at: stale) |> Repo.update!()

      web = conn |> recycle_with_headers() |> get(~p"/client/orders/active") |> json_response(200)
      assert web == %{"data" => []}

      mobile =
        conn
        |> recycle_with_headers()
        |> get(~p"/client/orders/active?scope=all&limit=1")
        |> json_response(200)

      assert [%{"id" => id}] = mobile["data"]
      assert id == order.id
      assert mobile["next_cursor"] == nil
    end

    test "lists orders of the current session only", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)
      conn = post(conn, ~p"/client/orders", order_params(branch, cart_id))
      order_id = json_response(conn, 200)["data"]["id"]

      body =
        conn |> recycle_with_headers() |> get(~p"/client/orders/active") |> json_response(200)

      assert [%{"id" => ^order_id, "status" => "created", "items" => [_]}] = body["data"]

      other = build_conn() |> get(~p"/client/orders/active") |> json_response(200)
      assert other["data"] == []
    end

    test "hides finished and stale orders", %{conn: conn, branch: branch, product: product} do
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)
      conn = post(conn, ~p"/client/orders", order_params(branch, cart_id))
      order = Repo.get!(Order, json_response(conn, 200)["data"]["id"])

      order |> Ecto.Changeset.change(status: :completed) |> Repo.update!()

      assert conn
             |> recycle_with_headers()
             |> get(~p"/client/orders/active")
             |> json_response(200) == %{"data" => []}

      stale = DateTime.add(DateTime.utc_now(:second), -8, :hour)
      order |> Ecto.Changeset.change(status: :ready, inserted_at: stale) |> Repo.update!()

      assert conn
             |> recycle_with_headers()
             |> get(~p"/client/orders/active")
             |> json_response(200) == %{"data" => []}
    end
  end

  describe "authenticated client" do
    test "orders paginate newest first across equal timestamps and stay client scoped", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      client = insert(:client)
      other_client = insert(:client)
      at = ~U[2026-01-01 12:00:00Z]

      orders =
        for n <- 1..8 do
          order = OrderFixtures.order_fixture(branch.id, product: product)

          order
          |> Ecto.Changeset.change(
            client_id: client.id,
            inserted_at: DateTime.add(at, div(n, 3), :second)
          )
          |> Repo.update!()
        end

      other = OrderFixtures.order_fixture(branch.id, product: product)

      other
      |> Ecto.Changeset.change(
        client_id: other_client.id,
        inserted_at: DateTime.add(at, 10, :second)
      )
      |> Repo.update!()

      expected =
        orders
        |> Enum.sort_by(fn order -> {order.inserted_at, order.id} end, :desc)
        |> Enum.map(& &1.id)

      actor = authorize(conn, client)
      first = actor |> get(~p"/client/orders?limit=6") |> json_response(200)
      assert length(first["data"]) == 6
      assert is_binary(first["next_cursor"])

      second =
        actor
        |> get(~p"/client/orders?limit=6&cursor=#{first["next_cursor"]}")
        |> json_response(200)

      assert length(second["data"]) == 2
      assert second["next_cursor"] == nil
      assert Enum.map(first["data"] ++ second["data"], & &1["id"]) == expected

      legacy = actor |> get(~p"/client/orders") |> json_response(200)
      assert Map.keys(legacy) == ["data"]
      assert Enum.map(legacy["data"], & &1["id"]) == expected
    end

    test "orders reject invalid page parameters", %{conn: conn} do
      actor = authorize(conn, insert(:client))

      for path <- [
            "/client/orders?limit=0",
            "/client/orders?limit=51",
            "/client/orders?limit=abc",
            "/client/orders?cursor=abc",
            "/client/orders?limit=6&cursor=abc"
          ] do
        assert %{"error" => "invalid_pagination"} =
                 actor |> get(path) |> contract_json_response(400)
      end
    end

    defp authorize(conn, client),
      do:
        put_req_header(
          conn,
          "authorization",
          "Bearer " <> ClientToken.issue(client.id).access_token
        )

    test "switching clients in one session cannot expose or mutate the first client's order", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      insert(:zvonok_settings)
      client_a = insert(:client, phone: "+79995550001")
      client_b = insert(:client, phone: "+79995550002")
      assert Delivest.Identity.client_auth_enabled?()
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)

      assert %{"data" => %{"id" => _}} =
               conn |> authorize(client_a) |> get(~p"/client/me") |> json_response(200)

      order_id =
        conn
        |> authorize(client_a)
        |> post(
          ~p"/client/orders",
          order_params(branch, cart_id, %{"guest_session_access" => true})
        )
        |> json_response(200)
        |> get_in(["data", "id"])

      assert Repo.get!(Order, order_id).client_id == client_a.id
      refute Repo.get!(Order, order_id).guest_session_access
      guest = recycle_with_headers(conn)
      switched = authorize(guest, client_b)

      for actor <- [guest, switched] do
        assert %{"error" => "order_not_found"} =
                 actor |> get(~p"/client/orders/#{order_id}") |> json_response(404)

        assert actor |> get(~p"/client/orders/active") |> json_response(200) == %{"data" => []}

        assert %{"error" => "order_not_found"} =
                 actor |> post(~p"/client/orders/#{order_id}/cancel") |> json_response(404)

        assert %{"error" => "order_not_found"} =
                 actor |> post(~p"/client/orders/#{order_id}/pay") |> json_response(404)

        assert %{"error" => "order_not_found"} =
                 actor
                 |> post(~p"/client/orders/#{order_id}/push", %{})
                 |> json_response(404)
      end

      assert switched |> get(~p"/client/orders") |> json_response(200) == %{"data" => []}
      assert Repo.get!(Order, order_id).status == :created
    end

    test "guest order remains available to that session after sign-in", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      insert(:zvonok_settings)
      client = insert(:client)
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)

      order_id =
        conn
        |> post(~p"/client/orders", order_params(branch, cart_id))
        |> json_response(200)
        |> get_in(["data", "id"])

      assert Repo.get!(Order, order_id).guest_session_access
      signed_in = conn |> recycle_with_headers() |> authorize(client)

      assert %{"data" => %{"id" => ^order_id}} =
               signed_in |> get(~p"/client/orders/#{order_id}") |> json_response(200)

      assert [%{"id" => ^order_id}] =
               signed_in
               |> get(~p"/client/orders/active")
               |> json_response(200)
               |> Map.fetch!("data")

      other_session = build_conn() |> authorize(client)

      assert %{"error" => "order_not_found"} =
               other_session |> get(~p"/client/orders/#{order_id}") |> json_response(404)
    end

    test "orders are linked to the client and the address is remembered", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      client = insert(:client, phone: "+79995556677")
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)

      params =
        order_params(branch, cart_id, %{
          "fulfillment_type" => "delivery",
          "customer_phone" => "+79990001122",
          "address" => %{"street" => "Ленина", "house" => "1"}
        })

      data =
        conn |> authorize(client) |> post(~p"/client/orders", params) |> json_response(200)

      order_id = data["data"]["id"]
      assert Repo.get!(Order, order_id).client_id == client.id

      assert [%{street: "Ленина", house: "1"}] =
               Delivest.Identity.list_client_addresses(client.id)

      other_device =
        build_conn() |> put_req_header("x-forwarded-for", "203.0.113.9") |> authorize(client)

      assert [%{"id" => ^order_id}] =
               other_device
               |> get(~p"/client/orders/active")
               |> json_response(200)
               |> Map.fetch!("data")

      assert [%{"id" => ^order_id}] =
               other_device |> get(~p"/client/orders") |> json_response(200) |> Map.fetch!("data")
    end

    test "a past order is repeated into the cart without unavailable products", %{
      conn: conn,
      branch: branch,
      product: product
    } do
      client = insert(:client, phone: "+79995556678")
      retired = insert_branch_product(branch.id, price: 100)
      stopped = insert_branch_product(branch.id, price: 100)
      conn = start_session(conn, branch)
      {conn, cart_id} = cart_with_product(conn, branch, product)
      conn = post(conn, ~p"/client/cart/#{cart_id}/items/#{product.id}")
      conn = post(recycle_with_headers(conn), ~p"/client/cart/#{cart_id}/items/#{retired.id}")
      conn = post(recycle_with_headers(conn), ~p"/client/cart/#{cart_id}/items/#{stopped.id}")

      order_id =
        conn
        |> recycle_with_headers()
        |> authorize(client)
        |> post(~p"/client/orders", order_params(branch, cart_id))
        |> json_response(200)
        |> get_in(["data", "id"])

      retired |> Ecto.Changeset.change(is_active: false) |> Repo.update!()

      staff =
        insert(:staff, role: build(:role, permissions: ["stops.update"]), branches: [branch])

      assert {:ok, _stop} = Delivest.Net.Stops.stop(staff, branch.id, stopped, :until_resumed)

      conn = conn |> recycle_with_headers() |> get(~p"/client/cart?branch_id=#{branch.id}")
      new_cart_id = json_response(conn, 200)["data"]["id"]

      assert %{"items" => [%{"product_id" => product_id, "quantity" => 2}]} =
               conn
               |> recycle_with_headers()
               |> authorize(client)
               |> post(~p"/client/cart/#{new_cart_id}/repeat/#{order_id}")
               |> json_response(200)
               |> Map.fetch!("data")

      assert product_id == product.id

      assert %{"error" => "order_not_found"} =
               conn
               |> recycle_with_headers()
               |> authorize(insert(:client, phone: "+79995556679"))
               |> post(~p"/client/cart/#{new_cart_id}/repeat/#{order_id}")
               |> json_response(404)
    end
  end

  test "order creation is rate limited per client IP", %{conn: conn} do
    statuses =
      for _ <- 1..11 do
        conn
        |> recycle_with_headers()
        |> post(~p"/client/orders", %{})
        |> Map.fetch!(:status)
      end

    assert Enum.take(statuses, 10) |> Enum.all?(&(&1 == 422))
    assert List.last(statuses) == 429
  end

  test "a phone number alone cannot spend a client's stars", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    Repo.get_by!(BranchInfo, branch_id: branch.id)
    |> BranchInfo.changeset(%{"loyalty" => %{"enabled" => true, "shop_enabled" => true}})
    |> Repo.update!()

    Cachex.clear(:branch_cache)
    product |> Ecto.Changeset.change(stars_price: 1) |> Repo.update!()
    conn = start_session(conn, branch)
    {conn, cart_id} = cart_with_product(conn, branch, product)
    {:ok, _, _} = Delivest.Oms.Carts.add_star_item(cart_id, product.id)
    conn = post(conn, ~p"/client/orders", order_params(branch, cart_id))
    assert json_response(conn, 422)["error"] == "points_unavailable"
  end
end
