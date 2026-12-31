defmodule Delivest.Net.PublicOfferTest do
  use ExUnit.Case, async: true

  alias Delivest.Net.{MenuView, PublicOffer}

  test "prepared offers and fallback projections share the same public fields" do
    product = %{id: "item", name: "Lunch", price: 500, media: nil, calories: 0, stars_reward: 3}
    projection = product |> MenuView.build_product() |> Map.put(:popular, true)
    stopped = %{products: MapSet.new(), modifiers: MapSet.new(), groups: %{}, rewards: %{}}

    offer = PublicOffer.data(projection, stopped)
    assert offer == Map.merge(projection, %{stopped: false, modifier_groups: []})
    assert offer.nutrition == %{calories: 0, proteins: nil, fats: nil, carbohydrates: nil}
    assert is_nil(MenuView.build_product(Map.delete(product, :calories)).nutrition)

    extra = Map.put(projection, :crm, %{provider: :frontpad})
    assert PublicOffer.data(extra, stopped) == offer
    assert PublicOffer.data(Map.delete(extra, :slug), stopped) == offer

    assert PublicOffer.data(projection, %{stopped | rewards: %{"item" => 5}}) ==
             %{offer | stars_reward: 5}
  end
end
