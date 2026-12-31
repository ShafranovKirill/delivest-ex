defmodule Delivest.Oms.Orders.Assembler do
  alias Delivest.Identity.Client
  alias Delivest.Oms.Order
  alias Delivest.Repo
  alias Delivest.Oms.Order.AppliedPromotion

  def changeset(
        %Order{} = order,
        attrs,
        %{cart: cart, lines: lines, client_id: client_id, pricing: pricing} = changes
      ) do
    delivery =
      case Map.get(changes, :delivery, 0) do
        %{price: price} -> price
        price when is_integer(price) -> price
      end

    timing = Map.get(changes, :timing) || %{}

    params =
      attrs
      |> snapshot(client_id, order)
      |> local_cook_by(cart.branch_id, timing)
      |> Map.merge(%{
        "cart_id" => cart.id,
        "branch_id" => cart.branch_id,
        "client_id" => client_id,
        "total_amount" => total_amount(changes, lines, delivery),
        "subtotal_amount" => pricing.subtotal,
        "discount_amount" => pricing.discount,
        "points_spent" => pricing.points,
        "points_earned" => if(client_id, do: pricing.points_earned, else: 0),
        "delivery_amount" => delivery
      })

    order
    |> Order.changeset(params)
    |> then(fn changeset ->
      if estimate = timing[:estimate] do
        changeset
        |> Ecto.Changeset.put_change(:estimated_ready_at, estimate.ready_at)
        |> Ecto.Changeset.put_change(:estimated_delivery_at, estimate.delivered_at)
      else
        changeset
      end
    end)
    |> Ecto.Changeset.put_assoc(:items, lines.items)
    |> Ecto.Changeset.put_embed(:promotions, Enum.map(pricing.applied, &applied/1))
  end

  defp total_amount(%{pricing_snapshot: snapshot}, _lines, _delivery), do: snapshot.total
  defp total_amount(_changes, lines, delivery), do: lines.total_amount + delivery

  defp snapshot(attrs, nil, _order), do: attrs
  defp snapshot(attrs, client_id, %Order{client_id: client_id}), do: attrs

  defp snapshot(attrs, client_id, _order) do
    case Repo.get(Client, client_id) do
      %Client{} = client ->
        attrs
        |> put_blank("customer_phone", client.phone)
        |> put_blank("customer_name", client.name)

      nil ->
        attrs
    end
  end

  defp local_cook_by(attrs, _branch_id, %{cook_by: %DateTime{} = value}),
    do: Map.put(attrs, "cook_by", value)

  defp local_cook_by(%{"cook_by" => value} = attrs, branch_id, _timing),
    do: Map.put(attrs, "cook_by", Delivest.LocalTime.parse(value, branch_id))

  defp local_cook_by(attrs, _branch_id, _timing), do: attrs

  defp put_blank(attrs, key, value) do
    if attrs[key] in [nil, ""], do: Map.put(attrs, key, value), else: attrs
  end

  defp applied(applied) do
    %AppliedPromotion{
      promotion_id: applied.promotion_id,
      promo_code_id: applied.promo_code_id,
      name: applied.name,
      code: applied.code,
      discount: applied.discount,
      crm_certificate: Map.get(applied, :crm_certificate),
      certificate_export_mode: Map.get(applied, :certificate_export_mode),
      gift_product_ids:
        if(
          applied.gift_choice &&
            length(applied.gift_choice.selected) == applied.gift_choice.required,
          do: applied.gift_choice.selected,
          else: []
        )
    }
  end
end
