defmodule Delivest.Net.PublicOffer do
  @moduledoc "Public product DTO shared by catalog projections."

  def data(product, stopped) do
    groups = Map.get(stopped.groups, product.id, [])
    unavailable = Map.get(stopped, :unavailable_components) || MapSet.new()
    product = public_fields(product, stopped.rewards)

    Map.merge(product, %{
      stopped:
        MapSet.member?(stopped.products, product.id) or
          (product.is_combo and
             (not Delivest.Net.ComboAvailability.valid_groups?(groups) or
                Enum.any?(groups, fn group ->
                  group.min == 1 and
                    Enum.all?(group.modifiers, fn modifier ->
                      MapSet.member?(stopped.modifiers, modifier.id) or
                        MapSet.member?(unavailable, modifier.component_product_id)
                    end)
                end))),
      modifier_groups: for(group <- groups, do: group_data(group, stopped.modifiers, unavailable))
    })
  end

  # Only reuse an exact public projection. Unknown keys must never reach the response.
  defp public_fields(
         %{
           id: _,
           name: _,
           slug: _,
           old_price: _,
           price: _,
           stars_reward: _,
           description: _,
           quantity: _,
           weight: _,
           measure_unit: _,
           nutrition: _,
           is_active: _,
           is_combo: _,
           tags: _,
           suggested: _,
           popular: _,
           photo_url: _,
           photo_variants: _
         } = product,
         rewards
       )
       when map_size(product) == 18 and map_size(rewards) == 0,
       do: product

  defp public_fields(product, rewards) do
    %{
      id: product.id,
      name: product.name,
      slug: Map.get(product, :slug),
      old_price: Map.get(product, :old_price),
      price: product.price,
      stars_reward: Map.get(rewards, product.id, Map.get(product, :stars_reward)),
      description: Map.get(product, :description),
      quantity: Map.get(product, :quantity),
      weight: Map.get(product, :weight),
      measure_unit: Map.get(product, :measure_unit, "g"),
      nutrition: Map.get(product, :nutrition),
      is_active: Map.get(product, :is_active),
      is_combo: Map.get(product, :is_combo, false),
      tags: Map.get(product, :tags, []),
      suggested: Map.get(product, :suggested, false),
      popular: Map.get(product, :popular, false),
      photo_url: Map.get(product, :photo_url),
      photo_variants: Map.get(product, :photo_variants, [])
    }
  end

  defp group_data(group, stopped_modifiers, unavailable) do
    %{
      id: group.id,
      name: group.name,
      min: group.min,
      max: group.max,
      is_size: group.is_size,
      modifiers:
        for m <- group.modifiers do
          %{
            id: m.id,
            name: m.name,
            price: m.price,
            max_quantity: m.max_quantity,
            component_product_id: m.component_product_id,
            is_default: m.is_default,
            weight: m.weight,
            photo_url: Delivest.Net.Modifiers.photo_url(m),
            stopped:
              MapSet.member?(stopped_modifiers, m.id) or
                MapSet.member?(unavailable, m.component_product_id)
          }
        end
    }
  end
end
