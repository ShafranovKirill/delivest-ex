defmodule Delivest.Net.MenuView do
  @type product :: %{
          id: binary(),
          name: String.t(),
          slug: String.t() | nil,
          old_price: term(),
          price: integer(),
          description: String.t() | nil,
          quantity: integer() | nil,
          weight: integer() | nil,
          measure_unit: String.t(),
          nutrition: map() | nil,
          is_active: boolean() | nil,
          tags: [%{id: binary(), name: String.t(), icon_url: String.t() | nil}],
          popular: boolean(),
          suggested: boolean(),
          photo_url: String.t() | nil,
          photo_variants: [%{url: String.t(), width: pos_integer()}]
        }

  @type category :: %{
          id: binary(),
          name: String.t(),
          order: number() | nil,
          is_active: boolean() | nil,
          products: [product()]
        }

  @type t :: [category()]

  @empty_popular MapSet.new()

  def build(categories, tags \\ %{}, popular \\ @empty_popular) when is_list(categories) do
    Enum.map(categories, &build_category(&1, tags, popular))
  end

  defp build_category(category, tags, popular) do
    %{
      id: category.id,
      name: category.name,
      order: Map.get(category, :order),
      is_active: Map.get(category, :is_active),
      products: Enum.map(category.products || [], &build_product(&1, tags, popular))
    }
  end

  defp nutrition(product) do
    calories = Map.get(product, :calories)
    proteins = Map.get(product, :proteins)
    fats = Map.get(product, :fats)
    carbohydrates = Map.get(product, :carbohydrates)

    if is_nil(calories) and is_nil(proteins) and is_nil(fats) and is_nil(carbohydrates) do
      nil
    else
      %{calories: calories, proteins: proteins, fats: fats, carbohydrates: carbohydrates}
    end
  end

  def build_product(product, tags \\ %{}, popular \\ @empty_popular) do
    %{
      id: product.id,
      name: product.name,
      slug: Map.get(product, :slug),
      old_price: Map.get(product, :old_price),
      price: product.price,
      stars_reward: Map.get(product, :stars_reward),
      description: Map.get(product, :description),
      quantity: Map.get(product, :quantity),
      weight: Map.get(product, :weight),
      measure_unit: to_string(Map.get(product, :measure_unit) || :g),
      nutrition: nutrition(product),
      is_active: Map.get(product, :is_active),
      is_combo: Map.get(product, :is_combo, false),
      tags: product |> Map.get(:tags, []) |> Enum.flat_map(&List.wrap(tags[&1])),
      popular: MapSet.member?(popular, product.id),
      suggested: Map.get(product, :suggested, false),
      photo_url: Delivest.Media.thumb_url_from_file(product.media),
      photo_variants: Delivest.Media.photo_variants_from_file(product.media)
    }
  end
end
