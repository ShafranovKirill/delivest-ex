defmodule Delivest.Loyalty.Redeem do
  alias Delivest.{Loyalty, Money}
  alias Delivest.Promo.Result

  def plan(%Result{} = result, attrs, client_id, branch_id) do
    case requested(attrs["spend_points"]) do
      0 -> {:ok, result}
      stars -> validate(result, stars, client_id, branch_id)
    end
  end

  def reapply(%Result{} = result, stars) when is_integer(stars) and stars > 0,
    do: {:ok, reduce(result, min(stars, payable_stars(result)) * 100)}

  def reapply(%Result{} = result, _stars), do: {:ok, result}

  def max_stars(%Result{} = result, settings, balance) do
    min(min(percentage_limit(result, settings), payable_stars(result)), balance)
  end

  def available(_result, _cart, nil), do: 0

  def available(result, cart, client_id) do
    settings = Loyalty.settings(cart.branch_id)

    if Loyalty.enabled?(cart.branch_id) and settings.spend_enabled == true,
      do: max_after_rewards(result, settings, Loyalty.balance(client_id), cart, result.products),
      else: 0
  end

  def max_after_rewards(%Result{} = result, settings, balance, cart, products) do
    reserved = Delivest.Loyalty.Rewards.cost(cart, products)
    max_stars(result, settings, max(balance - reserved, 0))
  end

  defp payable_stars(result), do: div(Money.discountable(result.total), 100)

  defp percentage_limit(result, settings),
    do: div(result.total * (settings.max_percent || 50), 10_000)

  defp validate(result, stars, client_id, branch_id) do
    settings = Loyalty.settings(branch_id)

    cond do
      is_nil(client_id) or not Loyalty.enabled?(branch_id) or settings.spend_enabled != true ->
        {:error, :points_unavailable}

      stars > Loyalty.balance(client_id) ->
        {:error, :insufficient_points}

      stars > percentage_limit(result, settings) ->
        {:error, :points_over_limit}

      true ->
        {:ok, reduce(result, max_stars(result, settings, stars) * 100)}
    end
  end

  defp reduce(%Result{} = result, 0), do: result

  defp reduce(%Result{lines: lines} = result, kopecks) do
    shares = Money.distribute(kopecks, Enum.map(lines, & &1.total))
    spent = Enum.sum(shares)

    lines =
      Enum.zip_with(lines, shares, fn line, share -> %{line | total: line.total - share} end)

    %{
      result
      | lines: lines,
        total: result.total - spent,
        discount: result.discount + spent,
        points: div(spent, 100)
    }
  end

  defp requested(value) when is_integer(value) and value > 0, do: value

  defp requested(value) when is_binary(value) do
    case Integer.parse(value) do
      {stars, ""} when stars > 0 -> stars
      _invalid -> 0
    end
  end

  defp requested(_value), do: 0
end
