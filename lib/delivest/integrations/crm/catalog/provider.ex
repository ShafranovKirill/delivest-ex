defmodule Delivest.Integrations.Crm.Catalog.Provider do
  @moduledoc "Provider contract for reading the catalog used by price and availability checks."

  @type item :: %{external_id: String.t(), name: String.t() | nil, price: integer() | nil}
  @type result :: {:ok, [item()]} | {:pending, String.t()} | {:error, term()}

  @callback fetch_catalog(settings :: struct()) :: result()

  @spec fetch(module(), struct()) :: result()
  def fetch(module, settings) do
    if Code.ensure_loaded?(module) and function_exported?(module, :fetch_catalog, 1) do
      module.fetch_catalog(settings)
    else
      {:error, :unsupported_provider}
    end
  end
end
