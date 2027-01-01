defmodule Delivest.Integrations.Yookassa do
  import Ecto.Query
  alias Delivest.{Identity, Repo}
  alias Delivest.Integrations.{Health, StaffAccess}
  alias Delivest.Integrations.Health.Status
  alias Delivest.Integrations.Yookassa.{Api, Settings}
  alias Delivest.Features.Gate

  def get_settings, do: Repo.one(Settings) || %Settings{}

  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  def update_settings(staff, attrs) do
    if Identity.can?(staff, "admin") do
      previous = get_settings()

      case previous |> Settings.changeset(attrs) |> Repo.insert_or_update() do
        {:ok, settings} = result ->
          Health.invalidate_on_change(
            :yookassa,
            nil,
            previous,
            settings,
            [:shop_id, :secret_key]
          )

          result

        other ->
          other
      end
    else
      {:error, :forbidden}
    end
  end

  def configured?, do: Settings.complete?(get_settings())

  def ready? do
    StaffAccess.allowed?(:yookassa) and configured?() and
      match?(
        %{status: :ok, checked_at: checked_at} when not is_nil(checked_at),
        Health.get(:yookassa, nil)
      )
  end

  @doc "Read global payment readiness once for a prepared branch projection."
  def ready_snapshot? do
    case Repo.one(
           from s in Settings,
             left_join: h in Status,
             on: h.provider == "yookassa" and is_nil(h.branch_id),
             left_join: g in Gate,
             on: g.feature == "integration_yookassa" and g.scope_key == "franchise",
             select: {s, h.status, h.checked_at, g.enabled}
         ) do
      {%Settings{} = settings, :ok, checked_at, gate_enabled}
      when not is_nil(checked_at) and gate_enabled != false ->
        Settings.complete?(settings)

      _ ->
        false
    end
  end

  def webhook_url(token),
    do: Delivest.Integrations.Assembly.public_url() <> "/integrations/yookassa/" <> token

  def valid_webhook_token?(token) when is_binary(token) do
    case get_settings() do
      %Settings{webhook_token: expected} when is_binary(expected) ->
        Plug.Crypto.secure_compare(expected, token)

      _settings ->
        false
    end
  end

  def valid_webhook_token?(_token), do: false

  def health_check(%Settings{} = settings) do
    if Settings.complete?(settings) do
      case Api.me(settings) do
        {:ok, %{"account_id" => _id}} -> :ok
        {:ok, body} -> {:error, {:yookassa, body}}
        error -> error
      end
    else
      {:error, :yookassa_not_configured}
    end
  end

  def health_check(_settings), do: {:error, :yookassa_not_configured}

  def shop(%Settings{} = settings) do
    with {:ok, %{"account_id" => id} = body} <- Api.me(settings) do
      {:ok,
       %{
         account_id: id,
         test: body["test"] == true,
         enabled: body["status"] == "enabled",
         fiscalization: get_in(body, ["fiscalization", "provider"]),
         receipts_conflict: get_in(body, ["fiscalization", "enabled"]) == true
       }}
    end
  end
end
