defmodule DelivestWeb.Client.CartPromoControllerTest do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory

  setup %{conn: conn} do
    Cachex.clear(:franchise_cache)
    on_exit(fn -> Cachex.clear(:franchise_cache) end)

    branch = insert(:branch, is_active: true)
    pizza = insert_branch_product(branch.id, slug: "pizza", name: "Pizza", price: 50_000)
    insert_branch_product(branch.id, slug: "cola", name: "Cola", price: 9000)

    conn = put_req_header(conn, "x-forwarded-for", "promo-#{System.unique_integer([:positive])}")
    conn = get(conn, ~p"/client/cart?branch_id=#{branch.id}")
    cart_id = json_response(conn, 200)["data"]["id"]
    conn = recycle_with_headers(conn)
    conn = post(conn, ~p"/client/cart/#{cart_id}/items/#{pizza.id}")
    assert json_response(conn, 200)

    %{conn: recycle_with_headers(conn), branch: branch, cart_id: cart_id, pizza: pizza}
  end

  defp recycle_with_headers(conn) do
    forwarded = get_req_header(conn, "x-forwarded-for")
    conn |> recycle() |> put_req_header("x-forwarded-for", Enum.join(forwarded, ","))
  end

  test "applies a code and marks gift lines", %{conn: conn, branch: branch, cart_id: cart_id} do
    promo =
      insert_promotion(branch.id,
        kind: :public_code,
        name: "Cola gift",
        rules: ~s(then gift "cola")
      )

    insert_code(promo, code: "COLA")

    data =
      conn |> post(~p"/client/cart/#{cart_id}/promo_code", %{code: "cola"}) |> json_response(200)

    assert %{"promo_code" => %{"code" => "COLA", "status" => "applied"}, "total_amount" => 50_000} =
             data["data"]

    assert [%{"gift" => false}, %{"gift" => true, "name" => "Cola", "total_price" => 0}] =
             data["data"]["items"]

    assert [%{"name" => "Cola gift", "gifts" => [%{"name" => "Cola"}]}] =
             data["data"]["promotions"]
  end

  test "returns a typed error for an unknown code", %{conn: conn, cart_id: cart_id} do
    assert %{"error" => "promo_not_found"} =
             conn
             |> post(~p"/client/cart/#{cart_id}/promo_code", %{code: "nope"})
             |> json_response(422)
  end

  test "asks guests to sign in for personal codes", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    promo = insert_promotion(branch.id, kind: :personal_code)
    insert_code(promo, code: "PERSONAL", client_id: insert(:client).id)

    assert %{"error" => "promo_requires_client"} =
             conn
             |> post(~p"/client/cart/#{cart_id}/promo_code", %{code: "personal"})
             |> json_response(422)
  end

  test "recalculates after the fulfillment type changes", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    insert_promotion(branch.id, rules: "when fulfillment in (pickup) then discount 10%")

    data =
      conn
      |> put(~p"/client/cart/#{cart_id}/context", %{fulfillment_type: "pickup"})
      |> json_response(200)

    assert %{"total_amount" => 45_000, "discount_amount" => 5000, "fulfillment_type" => "pickup"} =
             data["data"]

    assert %{"error" => "validation_failed"} =
             conn
             |> recycle_with_headers()
             |> put(~p"/client/cart/#{cart_id}/context", %{fulfillment_type: "teleport"})
             |> json_response(422)
  end

  test "removes the code", %{conn: conn, branch: branch, cart_id: cart_id} do
    promo = insert_promotion(branch.id, kind: :public_code, rules: "then discount 100 rub")
    insert_code(promo, code: "HUNDRED")

    conn = post(conn, ~p"/client/cart/#{cart_id}/promo_code", %{code: "hundred"})
    assert json_response(conn, 200)["data"]["total_amount"] == 40_000

    data =
      conn
      |> recycle_with_headers()
      |> delete(~p"/client/cart/#{cart_id}/promo_code")
      |> json_response(200)

    assert %{"promo_code" => nil, "total_amount" => 50_000} = data["data"]
  end

  test "creates an order with the promotion summary", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id
  } do
    promo =
      insert_promotion(branch.id,
        kind: :public_code,
        name: "Minus",
        rules: "then discount 100 rub"
      )

    insert_code(promo, code: "MINUS")
    conn = post(conn, ~p"/client/cart/#{cart_id}/promo_code", %{code: "minus"})
    assert json_response(conn, 200)

    params = %{
      "cart_id" => cart_id,
      "branch_id" => branch.id,
      "fulfillment_type" => "pickup",
      "payment_method" => "cash",
      "expected_total" => 40_000
    }

    data =
      conn |> recycle_with_headers() |> post(~p"/client/orders", params) |> json_response(200)

    assert %{
             "total_amount" => 40_000,
             "subtotal_amount" => 50_000,
             "discount_amount" => 10_000,
             "promotions" => [%{"name" => "Minus", "code" => "MINUS", "discount" => 10_000}]
           } = data["data"]
  end

  test "shows sale prices in the menu", %{conn: conn, branch: branch} do
    category = insert(:category)

    {:ok, _} =
      Delivest.Relations.create_relation(
        Delivest.Repo,
        "Branch",
        branch.id,
        "Category",
        category.id
      )

    burger =
      insert_branch_product(branch.id, slug: "burger", price: 50_000, category_id: category.id)

    insert_promotion(branch.id, rules: ~s(then price "burger" 399))

    data = conn |> get(~p"/client/branches/#{branch.id}/menu") |> json_response(200)
    products = Enum.flat_map(data["data"], & &1["products"])

    assert [%{"price" => 39_900, "old_price" => 50_000}] =
             Enum.filter(products, &(&1["id"] == burger.id))
  end

  test "gift API validates full sets, ownership, clear, availability and context", %{
    conn: conn,
    branch: branch,
    cart_id: cart_id,
    pizza: pizza
  } do
    promo = insert_promotion(branch.id, rules: ~s|then gift ("pizza", "cola") x2|)
    cola = Delivest.Net.list_branch_products_by_slugs(branch.id, ["cola"])["cola"]
    path = ~p"/client/cart/#{cart_id}/promotions/#{promo.id}/gifts"

    for ids <- [[pizza.id], [pizza.id, pizza.id], [pizza.id, Ecto.UUID.generate()]] do
      assert %{"error" => "promo_gift_invalid"} =
               conn |> put(path, %{product_ids: ids}) |> json_response(422)
    end

    chosen = conn |> put(path, %{product_ids: [pizza.id, cola.id]}) |> json_response(200)

    assert [%{"gift_choice" => %{"required" => 2, "selected" => selected}}] =
             chosen["data"]["promotions"]

    assert length(selected) == 2
    assert length(Enum.filter(chosen["data"]["items"], & &1["gift"])) == 2

    assert %{"error" => "cart_not_found"} =
             build_conn() |> put(path, %{product_ids: []}) |> json_response(404)

    Delivest.Net.Stops.replace_external(branch.id, "test", [cola.id])

    assert %{"error" => "promo_gift_not_available"} =
             conn |> put(path, %{product_ids: [pizza.id, cola.id]}) |> json_response(404)

    cleared = conn |> put(path, %{product_ids: []}) |> json_response(200)
    assert [%{"gift_choice" => %{"selected" => []}}] = cleared["data"]["promotions"]
    assert Enum.all?(cleared["data"]["items"], &(not &1["gift"]))

    assert %{"error" => "promo_gift_not_available"} =
             conn
             |> put(~p"/client/cart/#{cart_id}/promotions/#{Ecto.UUID.generate()}/gifts", %{
               product_ids: []
             })
             |> json_response(404)
  end
end
