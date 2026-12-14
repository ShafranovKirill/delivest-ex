defmodule Delivest.Storefront.MenuProjection do
  alias DelivestWeb.Plugs.Locale
  use Gettext, backend: DelivestWeb.Gettext

  @popular_category_id "00000000-0000-4000-8000-000000000001"
  @popular_label gettext_noop("Popular")

  def normalize_locale(locale) when locale in ["ru", "en"], do: locale
  def normalize_locale(_), do: Locale.default_locale()

  def localize(categories, locale) do
    Gettext.with_locale(DelivestWeb.Gettext, locale, fn ->
      Enum.map(categories, fn
        %{id: @popular_category_id} = category ->
          %{category | name: Gettext.gettext(DelivestWeb.Gettext, @popular_label)}

        category ->
          category
      end)
    end)
  end

  def index(%{menu: categories, prepared: true}), do: categories

  def index(%{menu: %{categories: categories}} = assigns),
    do: Enum.map(categories, &category_data(&1, stopped(assigns)))

  def index(%{menu: categories} = assigns) when is_list(categories),
    do: Enum.map(categories, &category_data(&1, stopped(assigns)))

  defp stopped(assigns) do
    %{
      products: Map.get(assigns, :stopped, MapSet.new()),
      modifiers: Map.get(assigns, :stopped_modifiers, MapSet.new()),
      groups: Map.get(assigns, :modifiers, %{}),
      rewards: Map.get(assigns, :rewards, %{}),
      popular: Map.get(assigns, :popular, MapSet.new())
    }
  end

  defp category_data(category, stopped) do
    %{
      id: category.id,
      name: category.name,
      order: Map.get(category, :order),
      is_active: Map.get(category, :is_active),
      products:
        for(
          product <- category.products || [],
          do: Delivest.Net.PublicOffer.data(product, stopped)
        )
    }
  end
end
