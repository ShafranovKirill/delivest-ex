defmodule Delivest.Franchise.CheckoutSignIn do
  @moduledoc "Coordinates the network checkout policy with its phone sign-in provider."

  alias Delivest.{Identity, Repo}
  alias Delivest.Franchise.{Settings, SettingsStore}
  alias Delivest.Integrations.Zvonok
  alias Delivest.Integrations.Zvonok.Settings, as: ProviderSettings

  def lock! do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended('checkout-sign-in', 0))")
  end

  def mode(%{client_auth_required: true}, _provider), do: "required"
  def mode(_settings, %{enabled: true}), do: "optional"
  def mode(_settings, _provider), do: "guest"

  def configure(staff, mode) when mode in ["guest", "optional", "required"] do
    if Identity.can?(staff, "franchise.update") do
      result =
        Repo.transaction(fn ->
          lock!()
          provider = Zvonok.get_settings()
          enable? = mode != "guest"

          if enable? != provider.enabled and not Identity.can?(staff, "admin") do
            Repo.rollback(:forbidden)
          end

          if (mode == "required" or (enable? and not provider.enabled)) and
               not ProviderSettings.complete?(provider) do
            Repo.rollback(:not_configured)
          end

          if enable? != provider.enabled do
            provider |> ProviderSettings.changeset(%{enabled: enable?}) |> persist!()
          end

          SettingsStore.get_uncached()
          |> Settings.changeset(%{client_auth_required: mode == "required"})
          |> persist!()
        end)

      SettingsStore.invalidate_cache()
      result
    else
      {:error, :forbidden}
    end
  end

  def configure(_staff, _mode), do: {:error, :invalid_mode}

  defp persist!(changeset) do
    case Repo.insert_or_update(changeset) do
      {:ok, record} -> record
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end
end
