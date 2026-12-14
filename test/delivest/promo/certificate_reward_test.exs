defmodule Delivest.Promo.CertificateRewardTest do
  use Delivest.DataCase, async: false
  import Delivest.Factory

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.Frontpad.Settings
  alias Delivest.Oms
  alias Delivest.Oms.{Carts, Orders}
  alias Delivest.Promo.CertificateReward

  setup do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Settings{api_key: "test-key"}
      }
    })

    product = insert_branch_product(branch.id, slug: "pizza", external_id: "001", price: 10_000)

    cert = %{
      "provider" => "frontpad",
      "reward" => true,
      "type" => "percent",
      "sale" => 10,
      "code" => "000012"
    }

    promo =
      insert_promotion(branch.id,
        kind: :public_code,
        rules: "then discount 10%",
        crm_certificate: cert
      )

    insert_code(promo, code: "SITE")
    {:ok, cart} = Carts.create_cart(%{session_id: Ecto.UUID.generate(), branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id, 1)
    %{branch: branch, cart: cart}
  end

  defp stub(response) do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.query_string == "get_certificate"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert URI.decode_query(body)["certificate"] == "000012"
      Req.Test.json(conn, response)
    end)
  end

  test "resolves scoped product prices and gifts", %{branch: branch} do
    snapshot = %{"type" => "product", "product_id" => "001", "price" => 0}
    assert {:ok, {:gift, "pizza", 1}} = CertificateReward.effect(snapshot, branch.id)

    assert {:ok, {:price, "pizza", 2500}} =
             CertificateReward.effect(%{snapshot | "price" => 2500}, branch.id)

    assert {:error, :product_not_found} = CertificateReward.effect(snapshot, insert(:branch).id)

    assert {:ok, {:amount, 50000, :cart}} =
             CertificateReward.effect(%{"type" => "amount", "amount" => 50000}, branch.id)
  end

  test "invalid and unavailable responses never attach the promo", %{cart: cart} do
    stub(%{"result" => "error", "error" => "invalid_certificate"})
    assert {:error, :promo_certificate_invalid} = Oms.apply_promo_code(cart.id, "SITE")
    stub(%{"result" => "error", "error" => "api_off"})
    assert {:error, :promo_certificate_unavailable} = Oms.apply_promo_code(cart.id, "SITE")
    assert is_nil(Carts.get_cart_by_id(cart.id).promo_code)
  end

  test "checkout rejects changed terms and succeeds on a later valid check", %{cart: cart} do
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, _} = Oms.apply_promo_code(cart.id, "SITE")
    attrs = %{"cart_id" => cart.id, "branch_id" => cart.branch_id, "fulfillment_type" => "pickup"}
    stub(%{"result" => "success", "sale" => "20"})
    assert {:error, :certificate, :promo_certificate_changed} = Orders.create_order(attrs)
    refute Repo.exists?(Oms.Order)
    stub(%{"result" => "success", "sale" => "10"})
    assert {:ok, %{total_amount: 9000}} = Orders.create_order(attrs)
  end
end
