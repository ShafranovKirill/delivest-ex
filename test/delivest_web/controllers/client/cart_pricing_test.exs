defmodule DelivestWeb.Client.CartPricingTest do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory

  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Oms.Carts
  alias Delivest.Oms.{CartPricing, CartView, Pricing}
  alias Delivest.Oms.Orders.Pricing, as: OrderPricing
  alias Delivest.Repo

  setup do
    Cachex.clear(:franchise_cache)
    branch = insert(:branch, is_active: true)
    Repo.insert!(%BranchInfo{branch_id: branch.id, loyalty: %LoyaltySettings{enabled: true}})
    product = insert_branch_product(branch.id, slug: "pizza", price: 50_000, stars_reward: 9)
    session = Ecto.UUID.generate()
    opts = [session_id: session, branch_id: branch.id]
    handler = make_ref()

    :ok =
      :telemetry.attach(handler, [:delivest, :oms, :cart, :pricing], &__MODULE__.record/4, self())

    on_exit(fn ->
      :telemetry.detach(handler)
      Cachex.clear(:franchise_cache)
    end)

    %{branch: branch, product: product, opts: opts}
  end

  def record(_, _, metadata, pid) when pid == self(),
    do: send(pid, {:priced, metadata.checkout_platform})

  def record(_, _, _, _), do: :ok

  defp assert_prices(platforms) do
    for platform <- platforms, do: assert_received({:priced, ^platform})
    refute_received {:priced, _}
  end

  defp request(opts) do
    build_conn()
    |> Plug.Test.put_req_cookie("session_id", opts[:session_id])
    |> put_req_header("x-forwarded-for", opts[:session_id])
  end

  test "preview returns the owner's revision and hides it from other sessions", %{
    branch: branch,
    product: product,
    opts: opts
  } do
    %{"data" => %{"id" => id}} =
      request(opts) |> get(~p"/client/cart?branch_id=#{branch.id}") |> json_response(200)

    %{"data" => %{"revision" => revision}} =
      request(opts) |> post(~p"/client/cart/#{id}/items/#{product.id}") |> json_response(200)

    path = ~p"/client/cart/#{id}/preview"
    body = %{"branch_id" => branch.id, "fulfillment_type" => "pickup", "spend_points" => false}

    assert %{"data" => %{"total" => 50_000, "cart_revision" => ^revision, "allowed_points" => 0}} =
             request(opts) |> post(path, body) |> json_response(200)

    assert %{"error" => "cart_not_found"} =
             request(session_id: Ecto.UUID.generate()) |> post(path, body) |> json_response(404)

    assert {:error, :product_unavailable} =
             Delivest.Cart.Commands.add_star_item_for_session(
               id,
               product.id,
               1,
               opts[:session_id],
               nil,
               []
             )
  end

  test "show, item, delivery, bootstrap and forced refresh each price once", %{
    branch: branch,
    product: product,
    opts: opts
  } do
    insert(:zvonok_settings)
    insert_promotion(branch.id, rules: "when fulfillment in (delivery) then discount 10%")
    path = ~p"/client/cart?branch_id=#{branch.id}"
    cart = request(opts) |> get(path) |> json_response(200) |> Map.fetch!("data")
    assert_prices([:web])
    id = cart["id"]
    on_exit(fn -> Cachex.del(:cart_cache, id) end)

    added =
      request(opts) |> post(~p"/client/cart/#{id}/items/#{product.id}") |> json_response(200)

    assert added["data"]["total_amount"] == 50_000
    assert_prices([:web])

    response =
      request(opts)
      |> put(~p"/client/cart/#{id}/context", %{fulfillment_type: "delivery"})
      |> json_response(200)

    assert_prices([:web])

    assert %{
             "total_amount" => 45_000,
             "discount_amount" => 5000,
             "points_earned" => 29,
             "base_stars" => 20,
             "product_stars" => 9,
             "revision" => revision
           } = response["data"]

    refute added["data"]["revision"] == revision

    Cachex.del(:cart_cache, id)

    for url <- [path, path, path <> "&force=true"] do
      data = request(opts) |> get(url) |> json_response(200)
      assert data["data"] == response["data"]
      assert_prices([:web])

      assert {:ok,
              %{total_amount: 50_000, discount_amount: 0, points_earned: 0, revision: ^revision}} =
               Cachex.get(:cart_cache, id)
    end

    client = insert(:client)
    %{access_token: token} = DelivestWeb.ClientToken.issue(client.id)
    bootstrap = "/client/session/bootstrap?branch_id=#{branch.id}"

    signed_in =
      request(opts)
      |> put_req_header("authorization", "Bearer " <> token)
      |> get(bootstrap)
      |> json_response(200)

    assert_prices([:web])
    assert Repo.get!(Delivest.Oms.Cart, id).client_id == client.id
    refute signed_in["cart"]["revision"] == revision
    signed_out = request(opts) |> get(bootstrap) |> json_response(200)
    assert_prices([:web])
    assert signed_out["cart"]["revision"] == revision
  end

  test "the same raw cart supports Android and web prices", %{
    branch: branch,
    product: product,
    opts: opts
  } do
    insert_promotion(branch.id, rules: "when order_channel in (android) then discount 10%")
    {:ok, cart} = Carts.session_cart(opts, nil, :create, checkout_platform: :android)
    on_exit(fn -> Cachex.del(:cart_cache, cart.id) end)
    assert_prices([:android])

    {:ok, _, android} =
      Carts.add_item_for_session(cart.id, product.id, 1, nil, opts[:session_id],
        checkout_platform: :android
      )

    assert_prices([:android])
    assert android.total_amount == 45_000
    {:ok, web} = Carts.session_cart(opts, nil, :existing, checkout_platform: :web)
    assert_prices([:web])
    assert web.total_amount == 50_000
    assert web.revision == android.revision
  end

  test "shared pricing stage preserves cent amounts in all three modes", %{
    branch: branch,
    product: product
  } do
    for cents <- [0, 1, 99, 100, 101] do
      cart = %CartView{
        branch_id: branch.id,
        session_id: Ecto.UUID.generate(),
        items: [
          %{
            key: "line",
            product_id: product.id,
            name: "Pizza",
            image_url: nil,
            price: cents,
            quantity: 1,
            total_price: cents,
            modifiers: []
          }
        ]
      }

      context = Pricing.context(cart, now: ~U[2026-12-30 12:00:00Z])
      results = for mode <- [:preview, :edit, :commit], do: Pricing.base(cart, context, mode)

      assert Enum.map(results, &{&1.subtotal, &1.discount, &1.total}) ==
               List.duplicate({cents, 0, cents}, 3)

      assert Enum.map(results, &Enum.map(&1.lines, fn line -> line.total end)) ==
               List.duplicate([cents], 3)
    end
  end

  test "preview and final pricing agree down to a cent", %{branch: branch, product: product} do
    now = ~U[2026-12-30 12:00:00Z]
    insert_promotion(branch.id, rules: "when fulfillment in (delivery) then discount 10%")

    for cents <- [0, 1, 99, 100, 101] do
      cart = %CartView{
        branch_id: branch.id,
        session_id: Ecto.UUID.generate(),
        fulfillment_type: "delivery",
        product_snapshot: %{product.id => product},
        items: [
          %{
            key: "line",
            product_id: product.id,
            name: product.name,
            image_url: nil,
            price: cents,
            quantity: 1,
            total_price: cents,
            modifiers: []
          }
        ]
      }

      preview = CartPricing.apply(cart, checkout_platform: :web, now: now)

      assert {:ok, final} =
               OrderPricing.run(
                 cart,
                 %{
                   "fulfillment_type" => "delivery",
                   "_checkout_platform" => :web,
                   "_pricing_now" => now
                 },
                 nil
               )

      assert {preview.subtotal_amount, preview.discount_amount, preview.total_amount,
              preview.points_earned} ==
               {final.subtotal, final.discount, final.total, final.points_earned}

      assert Enum.map(preview.items, & &1.total_price) == Enum.map(final.lines, & &1.total)
    end
  end

  test "validation is reused only for unchanged code and gifts", %{
    branch: branch,
    product: product,
    opts: opts
  } do
    cola = insert_branch_product(branch.id, slug: "cola", price: 9000)

    promo =
      insert_promotion(branch.id, kind: :public_code, rules: ~s|then gift ("pizza", "cola") x2|)

    insert_code(promo, code: "GIFTS")
    {:ok, cart} = Carts.get_or_create_cart(opts)
    on_exit(fn -> Cachex.del(:cart_cache, cart.id) end)
    {:ok, _, _} = Carts.add_item(cart.id, product.id)
    assert_prices([nil, nil])

    for expected <- [[:web, :web], [:web]] do
      response =
        request(opts)
        |> post(~p"/client/cart/#{cart.id}/promo_code", %{code: "GIFTS"})
        |> json_response(200)

      assert response["data"]["promo_code"]["code"] == "GIFTS"
      assert_prices(expected)
    end

    path = ~p"/client/cart/#{cart.id}/promotions/#{promo.id}/gifts"

    for expected <- [[:web, :web], [:web]] do
      response =
        request(opts) |> put(path, %{product_ids: [product.id, cola.id]}) |> json_response(200)

      assert length(Enum.filter(response["data"]["items"], & &1["gift"])) == 2
      assert response["data"]["total_amount"] == 50_000
      assert_prices(expected)
    end
  end
end
