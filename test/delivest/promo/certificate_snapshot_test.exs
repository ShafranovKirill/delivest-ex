defmodule Delivest.Promo.CertificateSnapshotTest do
  use Delivest.DataCase, async: true

  alias Delivest.Oms.Order
  alias Delivest.Oms.Orders.Assembler
  alias Delivest.Promo.{Basket, Compiled, Line, PromoCode, Promotion, Result, Strategy}

  for {benefit, effect, mode} <- [
        {%{"type" => "amount", "amount" => 2_000}, {:amount, 2_000, :cart}, "cart_amount"},
        {%{"type" => "percent", "sale" => 20}, {:percent, 20, :cart, nil}, "cart_percent"}
      ] do
    test "applied order keeps a copy of the linked certificate and its #{mode} export rule" do
      {benefit, effect, mode} = unquote(Macro.escape({benefit, effect, mode}))
      {compiled, code, basket} = promotion(benefit, [effect])

      pricing = Result.build(basket, [compiled], code, [], nil)

      changeset =
        Assembler.changeset(
          %Order{},
          %{"cart_id" => Ecto.UUID.generate()},
          %{
            cart: %{id: Ecto.UUID.generate(), branch_id: compiled.promotion.branch_id},
            lines: %{items: [], total_amount: 8_000},
            client_id: nil,
            pricing: pricing
          }
        )

      [applied_changeset] = Ecto.Changeset.get_embed(changeset, :promotions)
      applied = Ecto.Changeset.apply_changes(applied_changeset)
      assert applied.crm_certificate == compiled.promotion.crm_certificate
      assert applied.certificate_export_mode == mode

      loaded =
        applied
        |> Ecto.embedded_dump(:json)
        |> then(&Ecto.embedded_load(Delivest.Oms.Order.AppliedPromotion, &1, :json))

      assert loaded.crm_certificate == compiled.promotion.crm_certificate
      assert loaded.certificate_export_mode == mode
    end
  end

  test "percent export requires one uncapped cart effect matching the certificate" do
    for effects <- [
          [{:percent, 19, :cart, nil}],
          [{:percent, 20, :cart, 1_000}],
          [{:percent, 20, {:products, ["pizza"]}, nil}],
          [{:percent, 20, :cart, nil}, {:gift, "pizza", 1}]
        ] do
      {compiled, code, basket} = promotion(%{"type" => "percent", "sale" => 20}, effects)

      assert %{applied: [%{certificate_export_mode: nil}]} =
               Result.build(basket, [compiled], code, [], nil)
    end
  end

  defp promotion(benefit, effects) do
    promotion_id = Ecto.UUID.generate()

    promotion = %Promotion{
      id: promotion_id,
      branch_id: Ecto.UUID.generate(),
      kind: :public_code,
      name: "Promo",
      crm_certificate: Map.merge(%{"provider" => "frontpad", "code" => "CERT20"}, benefit)
    }

    code = %PromoCode{id: Ecto.UUID.generate(), promotion_id: promotion_id, code: "SITE20"}

    compiled = %Compiled{
      promotion: promotion,
      strategy: %Strategy{effects: effects}
    }

    basket = %Basket{
      lines: [%Line{base_price: 10_000, total: 8_000, quantity: 1}],
      discounts: %{promotion_id => 2_000}
    }

    {compiled, code, basket}
  end
end
