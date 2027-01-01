defmodule Delivest.Integrations.Assembly do
  @moduledoc "Runtime bindings supplied by the application composition root."

  @gettext_backend Application.compile_env!(:delivest, :integration_gettext_backend)

  defmacro __using__(_options) do
    backend = @gettext_backend

    quote do
      use Gettext, backend: unquote(backend)
    end
  end

  def endpoint, do: Application.fetch_env!(:delivest, :integration_endpoint)
  def public_url, do: endpoint().url()
  def seo_origin, do: Application.fetch_env!(:delivest, :integration_seo_origin).origin()

  def advertising_destination(slug),
    do: Application.fetch_env!(:delivest, :integration_advertising_destination).for_branch(slug)

  def gettext_backend, do: Application.fetch_env!(:delivest, :integration_gettext_backend)
end
