defmodule Delivest.Locale do
  @moduledoc "Supported application locales."
  @supported ["en", "ru"]

  def default, do: Application.get_env(:delivest, :default_locale, "en")
  def supported, do: @supported
  def normalize(locale) when locale in @supported, do: locale
  def normalize(_), do: default()
end
