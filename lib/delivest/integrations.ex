defmodule Delivest.Integrations do
  @moduledoc "Integration information exposed to staff presentation."

  alias Delivest.Integrations.Health
  alias Delivest.Repo

  @snapshot_global_integrations [
    {"yookassa", Delivest.Integrations.Yookassa.Settings, ~w(shop_id secret_key webhook_token)a},
    {"zvonok", Delivest.Integrations.Zvonok.Settings,
     ~w(public_key campaign_id webhook_token enabled dev_skip_calls login_call_mode)a},
    {"dadata", Delivest.Integrations.Dadata.Settings, ~w(api_key enabled)a},
    {"yandex_eda", Delivest.Integrations.YandexEda.Settings,
     ~w(partner_name push_client_id push_client_secret)a}
  ]

  def snapshot_global_integrations, do: @snapshot_global_integrations

  def snapshot_put_global_integration(key, attrs) do
    if not Repo.in_transaction?(),
      do: raise(ArgumentError, "snapshot integration requires a transaction")

    case Enum.find(@snapshot_global_integrations, fn {name, _, _} -> name == key end) do
      {_, module, fields} when is_map(attrs) ->
        allowed = MapSet.new(Enum.map(fields, &Atom.to_string/1))

        if Enum.all?(Map.keys(attrs), &MapSet.member?(allowed, &1)) do
          current = Repo.one(module) || struct(module)
          current |> module.changeset(attrs) |> Repo.insert_or_update()
        else
          {:error, :invalid_archive}
        end

      _ ->
        {:error, :invalid_archive}
    end
  end

  def network?(provider), do: Health.network?(provider)
  def for_network, do: Health.for_network()
  def for_branch(branch_id), do: Health.for_branch(branch_id)
end
