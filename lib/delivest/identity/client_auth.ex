defmodule Delivest.Identity.ClientAuth do
  alias Delivest.Integrations.Zvonok
  alias Delivest.Identity.{Client, Clients, Phone, PhoneConfirmation, PhoneConfirmations}
  alias Delivest.Repo

  @dev_tools Application.compile_env(:delivest, :auto_confirm_phone, false)

  @spec start(term(), String.t() | nil, atom()) ::
          {:ok, PhoneConfirmation.t(), String.t() | nil} | {:error, term()}
  def start(phone, session_id, purpose \\ :login) do
    with :ok <- ensure_enabled(),
         {:ok, phone} <- validate_phone(phone),
         {:ok, confirmation} <- serialized_confirmation(phone, session_id, purpose) do
      :ok = auto_confirm(confirmation)
      {:ok, confirmation, confirmation.call_number}
    end
  end

  defp serialized_confirmation(phone, session_id, purpose) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          lock_keys =
            ["phone:" <> phone] ++
              if(is_binary(session_id), do: ["session:" <> session_id], else: [])

          lock_keys
          |> Enum.sort()
          |> Enum.each(fn key ->
            Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key])
          end)

          confirmation(phone, session_id, purpose)
        end,
        timeout: 120_000
      )

    result
  end

  defp confirmation(phone, session_id, purpose) do
    case PhoneConfirmations.reusable(phone, session_id, purpose) do
      %PhoneConfirmation{} = confirmation -> {:ok, confirmation}
      nil -> request_new(phone, session_id, purpose)
    end
  end

  defp request_new(phone, session_id, purpose) do
    with :ok <- PhoneConfirmations.throttle(phone, session_id),
         {:ok, reservation} <- PhoneConfirmations.reserve(phone, session_id, purpose),
         {:ok, call} <- request_call(phone, Zvonok.login_call_mode()) do
      PhoneConfirmations.finish_request(reservation, call)
    end
  end

  @spec confirm_code(String.t(), String.t() | nil, term(), atom()) ::
          :ok | {:error, :not_found | :attempts_exhausted | {:invalid_code, non_neg_integer()}}
  def confirm_code(confirmation_id, session_id, code, purpose \\ :login) do
    with :ok <- ensure_enabled(),
         {:ok, id} <- PhoneConfirmations.verify_code(confirmation_id, session_id, code, purpose) do
      notify_confirmed(id)
      :ok
    end
  end

  @spec confirm_call(term(), term()) :: :ok | {:error, :not_found}
  def confirm_call(call_id, phone) when is_binary(call_id) do
    with phone when is_binary(phone) <- Phone.normalize(phone),
         {:ok, ids} <- PhoneConfirmations.confirm(call_id, phone) do
      Enum.each(ids, &notify_confirmed/1)
    else
      _ -> {:error, :not_found}
    end
  end

  def confirm_call(_call_id, _phone), do: {:error, :not_found}

  @spec complete(String.t(), String.t() | nil) ::
          {:ok, Client.t()}
          | {:error, :pending | :not_found | :client_blocked | Ecto.Changeset.t()}
  def complete(confirmation_id, session_id) do
    with :ok <- ensure_enabled(),
         {:ok, phone} <- PhoneConfirmations.consume(confirmation_id, session_id),
         {:ok, client} <- Clients.fetch_or_create_by_phone(phone) do
      ensure_active(client)
    end
  end

  @spec fetch_client(String.t()) :: {:ok, Client.t()} | {:error, :not_found | :client_blocked}
  def fetch_client(client_id) do
    with :ok <- ensure_enabled() do
      case Clients.get_active_client(client_id) do
        nil -> {:error, :not_found}
        client -> ensure_active(client)
      end
    end
  end

  def enabled?, do: Delivest.Integrations.Zvonok.enabled?()

  defp ensure_enabled, do: if(enabled?(), do: :ok, else: {:error, :auth_disabled})

  def subscribe(confirmation_id),
    do: Phoenix.PubSub.subscribe(Delivest.PubSub, PhoneConfirmations.topic(confirmation_id))

  defp notify_confirmed(id),
    do: Phoenix.PubSub.broadcast(Delivest.PubSub, PhoneConfirmations.topic(id), :phone_confirmed)

  defp request_call(phone, mode) do
    if skip_calls?(), do: fake_call(mode), else: real_call(phone, mode)
  end

  defp real_call(phone, :flash) do
    with {:ok, %{call_id: call_id, code: code}} <- Zvonok.request_flash(phone),
         do: {:ok, %{mode: :flash, call_id: call_id, code: code}}
  end

  defp real_call(phone, _inbound) do
    with {:ok, %{call_id: call_id, call_number: call_number}} <- Zvonok.request_call(phone),
         do: {:ok, %{mode: :inbound, call_id: call_id, call_number: call_number}}
  end

  defp fake_call(:flash),
    do: {:ok, %{mode: :flash, call_id: Ecto.UUID.generate(), code: "0000"}}

  defp fake_call(_inbound),
    do: {:ok, %{mode: :inbound, call_id: Ecto.UUID.generate(), call_number: "70000000000"}}

  defp auto_confirm(%PhoneConfirmation{purpose: :account_deletion, mode: :flash}), do: :ok

  defp auto_confirm(%PhoneConfirmation{confirmed_at: nil, call_id: call_id, phone: phone}) do
    if skip_calls?(), do: confirm_call(call_id, phone)
    :ok
  end

  defp auto_confirm(%PhoneConfirmation{}), do: :ok

  if @dev_tools do
    defp skip_calls?, do: Zvonok.get_settings().dev_skip_calls
  else
    defp skip_calls?, do: false
  end

  defp validate_phone(phone) do
    case Phone.normalize(phone) do
      nil -> {:error, :invalid_phone}
      phone -> {:ok, phone}
    end
  end

  defp ensure_active(%Client{status: :blocked}), do: {:error, :client_blocked}
  defp ensure_active(%Client{} = client), do: {:ok, client}
end
