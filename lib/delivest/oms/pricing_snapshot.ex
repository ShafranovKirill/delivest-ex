defmodule Delivest.Oms.PricingSnapshot do
  @moduledoc "Pure description of the amount presented or committed for a cart."

  defstruct [
    :owner_id,
    :branch_id,
    :cart_revision,
    :catalog_version,
    :priced_at,
    :lines,
    :subtotal,
    :discount,
    :goods_total,
    :delivery_amount,
    :delivery_zone_id,
    :total
  ]

  def from_pricing(cart, pricing, delivery \\ %{price: 0}, opts \\ []) do
    %__MODULE__{
      owner_id: Keyword.get(opts, :owner_id, cart.client_id || guest_owner(cart.session_id)),
      branch_id: cart.branch_id,
      cart_revision: cart.revision,
      catalog_version: cart.catalog_version,
      priced_at: Keyword.get(opts, :now),
      lines: Enum.map(pricing.lines, &line/1),
      subtotal: pricing.subtotal,
      discount: pricing.discount,
      goods_total: pricing.total,
      delivery_amount: delivery.price,
      delivery_zone_id: zone_id(delivery),
      total: pricing.total + delivery.price
    }
  end

  def confirm(%__MODULE__{}, nil), do: {:ok, :not_supplied}

  def confirm(%__MODULE__{total: total}, supplied) do
    if supplied == total or supplied == to_string(total),
      do: {:ok, :confirmed},
      else: {:error, :payment_amount_changed}
  end

  def guest_owner(session_id) when is_binary(session_id) do
    "guest:" <> (:crypto.hash(:sha256, session_id) |> Base.encode16(case: :lower))
  end

  def guest_owner(_session_id), do: nil

  defp line(line) do
    %{
      key: line.key,
      product_id: line.product_id,
      quantity: line.quantity,
      unit_price: line.base_price,
      base_total: line.base_price * line.quantity,
      total: line.total,
      gift: line.gift,
      stars_spent: line.stars,
      modifiers: line.modifiers
    }
  end

  defp zone_id(%{zone: %{id: id}}), do: id
  defp zone_id(_delivery), do: nil
end
