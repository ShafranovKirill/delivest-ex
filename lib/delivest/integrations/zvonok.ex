defmodule Delivest.Integrations.Zvonok do
  use Delivest.Integrations.Assembly

  alias Delivest.{Identity, Repo}
  alias Delivest.Franchise.{CheckoutSignIn, SettingsStore}
  alias Delivest.Integrations.Health
  alias Delivest.Integrations.Zvonok.{Api, Settings}

  @spec request_call(String.t()) ::
          {:ok, %{call_id: String.t(), call_number: String.t()}} | {:error, term()}
  def request_call(phone) do
    with {:ok, settings} <- fetch_settings() do
      settings |> Api.confirm(phone) |> track()
    end
  end

  @spec request_flash(String.t()) ::
          {:ok, %{call_id: String.t(), code: String.t()}} | {:error, term()}
  def request_flash(phone) do
    with {:ok, settings} <- fetch_settings() do
      settings |> Api.flash(phone) |> track()
    end
  end

  def dev_tools?, do: Application.get_env(:delivest, :auto_confirm_phone, false)

  def login_call_mode, do: get_settings().login_call_mode

  def health_check(settings),
    do: if(Settings.complete?(settings), do: :ok, else: {:error, :zvonok_not_configured})

  defp track({:ok, _call} = result) do
    Health.recovered(:zvonok, nil)
    result
  end

  defp track({:error, reason} = error) do
    Health.report(:zvonok, nil, __MODULE__, {:error, reason})
    error
  end

  @spec valid_webhook_token?(String.t()) :: boolean()
  def valid_webhook_token?(token) do
    case fetch_settings() do
      {:ok, settings} -> Plug.Crypto.secure_compare(settings.webhook_token, token)
      _ -> false
    end
  end

  def get_settings, do: Repo.one(Settings) || %Settings{}

  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  def update_settings(staff, attrs) do
    if Identity.can?(Identity.fresh_staff(staff), "admin") do
      result =
        Repo.transaction(fn ->
          CheckoutSignIn.lock!()
          previous = get_settings()
          changeset = Settings.changeset(previous, attrs)
          enabled? = Ecto.Changeset.get_field(changeset, :enabled)

          if enabled? != true and SettingsStore.get_uncached().client_auth_required do
            Repo.rollback(
              Ecto.Changeset.add_error(
                changeset,
                :enabled,
                gettext("Allow guest checkout before disabling phone sign-in.")
              )
            )
          end

          case Repo.insert_or_update(changeset) do
            {:ok, settings} -> {previous, settings}
            {:error, changeset} -> Repo.rollback(changeset)
          end
        end)

      case result do
        {:ok, {previous, settings}} ->
          Health.invalidate_on_change(:zvonok, nil, previous, settings, [
            :public_key,
            :campaign_id
          ])

          {:ok, settings}

        error ->
          error
      end
    else
      {:error, :forbidden}
    end
  end

  def configured?, do: Settings.complete?(get_settings())

  def enabled?, do: get_settings().enabled

  def webhook_url(token),
    do:
      Delivest.Integrations.Assembly.public_url() <>
        "/integrations/zvonok/" <> token <> "?call_id={ct_call_id}&phone={ct_phone}"

  defp fetch_settings do
    settings = get_settings()

    if Settings.complete?(settings),
      do: {:ok, settings},
      else: {:error, :zvonok_not_configured}
  end
end
