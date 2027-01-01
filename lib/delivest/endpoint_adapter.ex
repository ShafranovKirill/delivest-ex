defmodule Delivest.EndpointAdapter do
  @moduledoc "Runtime endpoint binding for infrastructure URLs and signed tokens."

  def endpoint, do: Application.fetch_env!(:delivest, :integration_endpoint)
  def url, do: Application.get_env(:delivest, endpoint(), [])[:url] || []
  def static_url, do: endpoint().static_url()

  def sign(salt, value), do: Phoenix.Token.sign(endpoint(), salt, value)
  def verify(salt, token, options), do: Phoenix.Token.verify(endpoint(), salt, token, options)
end
