defmodule Delivest.Promo.Effects.ProductPrices do
  alias Delivest.Money
  alias Delivest.Promo.{Basket, Compiled, Line}

  def apply(%Basket{} = basket, selected) do
    offers = offers_by_product(selected)
    limit = Money.discountable(Basket.total(basket))

    {lines, {priced, _remaining}} =
      Enum.map_reduce(basket.lines, {basket, limit}, &price_line(&1, &2, offers))

    %{priced | lines: lines}
  end

  def offers_by_product(selected),
    do: selected |> Enum.flat_map(&offers/1) |> Enum.group_by(&elem(&1, 0))

  def best(offers, base_price) do
    offers
    |> Enum.map(fn {_product_id, promotion_id, price} -> {price.(base_price), promotion_id} end)
    |> Enum.filter(fn {unit, _promotion_id} -> unit < base_price end)
    |> Enum.min_by(&elem(&1, 0), fn -> nil end)
  end

  defp price_line(%Line{gift: true} = line, acc, _offers), do: {line, acc}
  defp price_line(line, {_, 0} = acc, _offers), do: {line, acc}

  defp price_line(%Line{} = line, {basket, remaining} = acc, offers) do
    extra = Line.extra(line)

    case best(Map.get(offers, line.product_id, []), line.base_price - extra) do
      nil ->
        {line, acc}

      {unit, promotion_id} ->
        amount = min((line.base_price - extra - unit) * line.quantity, remaining)

        {Line.reduce(line, amount, promotion_id),
         {Basket.credit(basket, promotion_id, amount), remaining - amount}}
    end
  end

  def slugs({:price, slug, _price}), do: [slug]
  def slugs({:percent, _percent, {:products, slugs}, _cap}), do: slugs
  def slugs({:amount, _amount, {:products, slugs}}), do: slugs
  def slugs(_effect), do: []

  def unit_price({:price, _slug, price}, _base), do: price

  def unit_price({:percent, percent, _target, _cap}, base),
    do: base - Money.percent(base, percent)

  def unit_price({:amount, amount, _target}, base), do: max(base - amount, 0)

  defp offers(%Compiled{strategy: strategy} = compiled),
    do: Enum.flat_map(strategy.effects, &offer(&1, compiled))

  defp offer(effect, compiled) do
    effect
    |> slugs()
    |> Enum.map(&Compiled.product_id(compiled, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&{&1, compiled.promotion.id, fn base -> unit_price(effect, base) end})
  end
end
