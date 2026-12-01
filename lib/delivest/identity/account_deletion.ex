defmodule Delivest.Identity.AccountDeletion do
  import Ecto.Query

  alias Delivest.Identity.{AccountDeletionRequest, Client, ClientAuth, Phone, PhoneConfirmations}
  alias Delivest.Mobile.Session
  alias Delivest.Repo

  def status(%Session{client_id: client_id}),
    do: Repo.get_by(AccountDeletionRequest, client_id: client_id)

  def start(%Session{client_id: id} = session, %Client{id: id, phone: phone}) do
    case status(session) do
      %AccountDeletionRequest{} = request -> {:submitted, request}
      nil -> ClientAuth.start(phone, session.id, :account_deletion)
    end
  end

  def confirm_code(%Session{id: session_id}, id, code),
    do: ClientAuth.confirm_code(id, session_id, code, :account_deletion)

  def complete(%Session{id: session_id, client_id: client_id}, id) do
    Repo.transaction(fn ->
      now = DateTime.utc_now(:second)

      with %Session{} <- lock_active_session(session_id, client_id, now),
           %Client{phone: phone} <- lock_active_client(client_id),
           phone when is_binary(phone) <- Phone.normalize(phone) do
        case Repo.get_by(AccountDeletionRequest, client_id: client_id) do
          %AccountDeletionRequest{} = request -> request
          nil -> submit(id, session_id, client_id, phone, now)
        end
      else
        _ -> Repo.rollback(:unauthorized)
      end
    end)
  end

  defp submit(id, session_id, client_id, phone, now) do
    case PhoneConfirmations.consume_for_account_deletion(id, session_id, phone) do
      :ok ->
        Repo.insert!(%AccountDeletionRequest{client_id: client_id, submitted_at: now})

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp lock_active_session(session_id, client_id, now) do
    active_apps = from app in Delivest.Mobile.Application, where: app.active, select: app.app_id

    Repo.one(
      from s in Session,
        where:
          s.id == ^session_id and s.client_id == ^client_id and is_nil(s.revoked_at) and
            s.expires_at > ^now and s.app_id in subquery(active_apps),
        lock: "FOR UPDATE"
    )
  end

  defp lock_active_client(client_id) do
    Repo.one(
      from c in Client,
        where: c.id == ^client_id and c.status == :active and is_nil(c.deleted_at),
        lock: "FOR UPDATE"
    )
  end
end
