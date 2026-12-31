defmodule DelivestWeb.Client.CheckoutContractV1Test do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory

  alias Delivest.Oms.Order
  alias Delivest.Repo

  @fixture "contracts/checkout-v1.json"

  setup %{conn: conn} do
    fixture = @fixture |> File.read!() |> Jason.decode!()
    branch = insert(:branch, is_active: true)
    product = insert_branch_product(branch.id, price: fixture["cart"]["total_amount"])

    conn =
      put_req_header(conn, "x-forwarded-for", "contract-#{System.unique_integer([:positive])}")

    %{conn: conn, branch: branch, product: product, fixture: fixture}
  end

  defp recycle_with_headers(conn) do
    forwarded = get_req_header(conn, "x-forwarded-for")

    conn
    |> recycle()
    |> put_req_header("x-forwarded-for", Enum.join(forwarded, ","))
  end

  test "v1 minor units, stale revision, lost reply replay and changed request", context do
    %{conn: conn, branch: branch, product: product, fixture: fixture} = context
    assert fixture["version"] == 1
    assert fixture["money_unit"] == "minor"
    result = %Delivest.Promo.Result{total: fixture["cart"]["total_amount"]}

    assert Delivest.Loyalty.Redeem.max_stars(
             result,
             %{max_percent: fixture["rounding"]["max_percent"]},
             100
           ) == fixture["rounding"]["expected_points"]

    assert DateTime.shift_zone!(
             DateTime.from_iso8601(fixture["time"]["instant"]) |> elem(1),
             fixture["time"]["timezone"]
           )
           |> DateTime.to_naive()
           |> NaiveDateTime.to_iso8601() == fixture["time"]["branch_local"]

    conn = post(conn, ~p"/client/branches/#{branch.id}/select")
    assert json_response(conn, 200)
    conn = recycle_with_headers(conn)
    cart = conn |> get(~p"/client/cart?branch_id=#{branch.id}") |> json_response(200)
    cart_id = cart["data"]["id"]

    cart =
      conn
      |> recycle_with_headers()
      |> post(~p"/client/cart/#{cart_id}/items/#{product.id}")
      |> json_response(200)
      |> Map.fetch!("data")

    assert cart["total_amount"] == fixture["cart"]["total_amount"]
    request = fixture["request"] |> Map.merge(%{"branch_id" => branch.id, "cart_id" => cart_id})
    stale = %{request | "cart_revision" => fixture["cart"]["revision"]}

    assert %{"error" => error} =
             conn
             |> recycle_with_headers()
             |> post(~p"/client/orders", stale)
             |> json_response(409)

    assert error == fixture["retry"]["stale_revision_error"]
    request = %{request | "cart_revision" => cart["revision"]}
    key = fixture["retry"]["key"]

    first =
      conn
      |> recycle_with_headers()
      |> put_req_header("idempotency-key", key)
      |> post(~p"/client/orders", request)
      |> json_response(200)

    id = first["data"]["id"]
    assert first["data"]["status"] == fixture["retry"]["same_order_status"]
    assert first["data"]["total_amount"] == fixture["retry"]["same_order_total"]

    replay =
      conn
      |> recycle_with_headers()
      |> put_req_header("idempotency-key", key)
      |> post(~p"/client/orders", request)
      |> json_response(200)

    assert replay["data"]["id"] == id

    conflict =
      conn
      |> recycle_with_headers()
      |> put_req_header("idempotency-key", key)
      |> post(~p"/client/orders", Map.put(request, "comment", "changed"))
      |> json_response(409)

    assert conflict["error"] == fixture["retry"]["changed_payload_error"]

    invalid =
      conn
      |> recycle_with_headers()
      |> put_req_header("idempotency-key", "invalid")
      |> post(~p"/client/orders", request)
      |> json_response(422)

    assert invalid["error"] == fixture["retry"]["invalid_key_error"]
    assert Repo.aggregate(Order, :count) == 1
  end
end
