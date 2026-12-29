defmodule DelivestWeb.Client.OrderDeliveryTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory

  alias Delivest.Delivery
  alias Delivest.Oms.Order
  alias Delivest.Repo

  @square %{
    "type" => "Polygon",
    "coordinates" => [[[37.0, 55.0], [38.0, 55.0], [38.0, 56.0], [37.0, 56.0], [37.0, 55.0]]]
  }

  setup %{conn: conn} do
    branch = insert(:branch, is_active: true)
    product = insert_branch_product(branch.id, price: 300)
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))

    {:ok, _} = Delivery.update_settings(admin, branch.id, %{"mode" => "zones"})
    {:ok, zone} = Delivery.create_zone(admin, branch.id, @square)

    {:ok, _} =
      Delivery.update_zone(admin, branch.id, zone.id, %{
        "thresholds" => [
          %{"order_from" => 250, "price" => 150},
          %{"order_from" => 1000, "price" => 0}
        ]
      })

    conn =
      put_req_header(conn, "x-forwarded-for", "delivery-#{System.unique_integer([:positive])}")

    %{conn: conn, branch: branch, product: product, admin: admin}
  end

  defp cart(conn, branch, product, quantity \\ 1) do
    conn = post(conn, ~p"/client/branches/#{branch.id}/select")
    conn = conn |> recycle_with_ip() |> get(~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]

    conn =
      conn
      |> recycle_with_ip()
      |> post(~p"/client/cart/#{cart_id}/items/#{product.id}", %{quantity: quantity})

    assert json_response(conn, 200)
    {recycle_with_ip(conn), cart_id}
  end

  defp recycle_with_ip(conn) do
    forwarded = get_req_header(conn, "x-forwarded-for")
    conn |> recycle() |> put_req_header("x-forwarded-for", Enum.join(forwarded, ","))
  end

  defp params(branch, cart_id, address) do
    %{
      "cart_id" => cart_id,
      "branch_id" => branch.id,
      "fulfillment_type" => "delivery",
      "payment_method" => "cash",
      "customer_phone" => build(:client).phone,
      "address" => address
    }
  end

  test "the zone price is added to the order", %{conn: conn, branch: branch, product: product} do
    {conn, cart_id} = cart(conn, branch, product)
    address = %{"street" => "Ленина", "house" => "1", "latitude" => 55.5, "longitude" => 37.5}

    data =
      conn
      |> post(~p"/client/orders", params(branch, cart_id, address))
      |> json_response(200)
      |> Map.fetch!("data")

    assert %{"delivery_amount" => 150, "total_amount" => 450} = data
    assert %Order{delivery_amount: 150, total_amount: 450} = Repo.get!(Order, data["id"])
  end

  test "cash checkout confirms preview goods plus live delivery", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    {conn, cart_id} = cart(conn, branch, product)
    preview = conn |> get(~p"/client/cart?branch_id=#{branch.id}") |> json_response(200)
    preview = preview["data"]
    assert preview["total_amount"] == 300
    assert [%{"price" => 300, "total_price" => 300}] = preview["items"]

    address = %{"street" => "Ленина", "house" => "1", "latitude" => 55.5, "longitude" => 37.5}

    payload =
      params(branch, cart_id, address)
      |> Map.put("expected_total", preview["total_amount"])
      |> Map.put("cart_revision", preview["revision"])
      |> Map.put("confirmed_payment_total", 449)

    assert %{"error" => "payment_amount_changed"} =
             conn |> recycle_with_ip() |> post(~p"/client/orders", payload) |> json_response(422)

    refute Repo.get_by(Order, cart_id: cart_id)

    assert %{
             "data" =>
               %{"total_amount" => 450, "delivery_amount" => 150, "discount_amount" => 0} = data
           } =
             conn
             |> recycle_with_ip()
             |> post(~p"/client/orders", %{payload | "confirmed_payment_total" => 450})
             |> json_response(200)

    order = Repo.get!(Order, data["id"]) |> Repo.preload(:items)
    assert order.total_amount == preview["total_amount"] + order.delivery_amount
    assert [%{price: 300, quantity: 1}] = order.items
  end

  test "a changed two item price rejects the stale preview", %{
    conn: conn,
    branch: branch,
    product: product,
    admin: admin
  } do
    fixture = Jason.decode!(File.read!("test/fixtures/athena04.json"))["price_change"]

    assert {:ok, product} =
             Delivest.Net.update_product(admin, product, %{
               "price" => fixture["unit_price_before"]
             })

    {conn, cart_id} = cart(conn, branch, product, fixture["quantity"])
    preview = conn |> get(~p"/client/cart?branch_id=#{branch.id}") |> json_response(200)
    assert preview["data"]["total_amount"] == fixture["line_total_before"]

    assert {:ok, _} =
             Delivest.Net.update_product(admin, product, %{"price" => fixture["unit_price_after"]})

    address = %{"street" => "Ленина", "house" => "1", "latitude" => 55.5, "longitude" => 37.5}

    stale =
      params(branch, cart_id, address)
      |> Map.put("expected_total", fixture["line_total_before"])
      |> Map.put("confirmed_payment_total", fixture["line_total_before"])

    assert %{"error" => "price_changed"} =
             conn |> recycle_with_ip() |> post(~p"/client/orders", stale) |> json_response(422)

    refute Repo.get_by(Order, cart_id: cart_id)

    fresh =
      conn
      |> recycle_with_ip()
      |> get(~p"/client/cart?branch_id=#{branch.id}")
      |> json_response(200)

    assert fresh["data"]["total_amount"] == fixture["line_total_after"]
  end

  test "addresses outside the zones are refused", %{conn: conn, branch: branch, product: product} do
    {conn, cart_id} = cart(conn, branch, product)
    address = %{"street" => "Ленина", "house" => "1", "latitude" => 54.0, "longitude" => 37.5}

    assert %{"error" => "delivery_outside_zones"} =
             conn
             |> post(~p"/client/orders", params(branch, cart_id, address))
             |> json_response(422)
  end

  test "an address without a point is refused, no address at all is for the operator", %{
    conn: conn,
    branch: branch,
    product: product
  } do
    {conn, cart_id} = cart(conn, branch, product)
    payload = params(branch, cart_id, %{"street" => "Ленина", "house" => "1"})

    assert %{"error" => "delivery_no_coordinates"} =
             conn
             |> post(~p"/client/orders", payload)
             |> json_response(422)

    assert %{"data" => %{"delivery_amount" => 0}} =
             conn
             |> recycle_with_ip()
             |> post(~p"/client/orders", Map.put(payload, "address", %{}))
             |> json_response(200)
  end

  test "a small order is refused with the minimum", %{
    conn: conn,
    branch: branch,
    product: product,
    admin: admin
  } do
    [zone] = Delivery.list_zones(branch.id)

    {:ok, _} =
      Delivery.update_zone(admin, branch.id, zone.id, %{
        "thresholds" => [%{"order_from" => 500, "price" => 150}]
      })

    {conn, cart_id} = cart(conn, branch, product)
    address = %{"street" => "Ленина", "house" => "1", "latitude" => 55.5, "longitude" => 37.5}

    assert %{"error" => "delivery_below_minimum", "details" => %{"min_order" => 500}} =
             conn
             |> post(~p"/client/orders", params(branch, cart_id, address))
             |> json_response(422)
  end

  test "pickup has no delivery price", %{conn: conn, branch: branch, product: product} do
    {conn, cart_id} = cart(conn, branch, product)

    assert %{"data" => %{"delivery_amount" => 0, "total_amount" => 300}} =
             conn
             |> post(
               ~p"/client/orders",
               Map.put(params(branch, cart_id, %{}), "fulfillment_type", "pickup")
             )
             |> json_response(200)
  end
end
