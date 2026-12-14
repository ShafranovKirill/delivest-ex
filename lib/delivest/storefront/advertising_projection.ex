defmodule Delivest.Storefront.AdvertisingProjection do
  alias Delivest.Integrations.YandexAds

  def for_branch(branch_id) do
    branch_id
    |> YandexAds.public_config()
    |> Map.take(
      ~w(enabled counter_id generation feature_version ecommerce capture collection_basis webvisor)a
    )
  end
end
