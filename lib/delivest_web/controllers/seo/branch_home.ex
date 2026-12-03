defmodule DelivestWeb.Seo.BranchHome do
  @moduledoc "City-specific HTML for ordinary public branch home pages."

  alias Delivest.{Franchise, Identity}
  alias DelivestWeb.Seo.{Landing, SeoSite}

  def site(settings, path) do
    site = SeoSite.build(settings, path)

    with [slug] <- String.split(path, "/", trim: true),
         {:ok, slug} <- decode_slug(slug),
         {:ok, %{is_active: true} = branch} <-
           Identity.get_branch_by_slug(slug, preload: [:info]),
         city when is_binary(city) <- city(branch) do
      %{site | name: title(settings.name, city), description: description(settings.name, city)}
    else
      _ -> site
    end
  end

  def content(branch, path) do
    with [slug] <- String.split(path, "/", trim: true),
         {:ok, slug} <- decode_slug(slug),
         true <- slug == branch.slug,
         city when is_binary(city) <- city(branch) do
      settings = Franchise.get_settings()

      "<noscript><style>#app > .boot { display: none; }</style></noscript>" <>
        "<section data-public-branch=\"#{Landing.escape(branch.id)}\"><h1>" <>
        Landing.escape(title(settings.name, city)) <>
        "</h1><p>" <>
        Landing.escape(description(settings.name, city)) <>
        "</p></section>"
    else
      _ -> ""
    end
  end

  def decode_slug(segment) do
    slug = URI.decode(segment)

    if byte_size(slug) in 2..20 and Regex.match?(~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, slug),
      do: {:ok, slug},
      else: :error
  end

  defp city(%{info: %{city: city}}) when is_binary(city) do
    case String.trim(city) do
      "" -> nil
      city -> city
    end
  end

  defp city(_branch), do: nil

  # Keep the stored city name intact: grammatical inflection cannot be inferred reliably.
  defp title(name, city), do: "#{name} — доставка еды: #{city}"

  defp description(name, city),
    do: "#{name}: доставка еды. Город: #{city}. Выберите блюда и оформите заказ в меню филиала."
end
