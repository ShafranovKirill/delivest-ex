defmodule Delivest.Mobile.Devices do
  import Ecto.Query

  alias Delivest.Mobile.{Application, Device, Session}
  alias Delivest.Repo

  @max_staleness 14 * 24 * 60 * 60

  def put(%Session{} = session, token, allowed)
      when is_binary(token) and byte_size(token) in 1..4096 and is_boolean(allowed) do
    Repo.transaction(fn ->
      with %Session{} <-
             Repo.one(
               from s in Session,
                 where: s.id == ^session.id and is_nil(s.revoked_at),
                 lock: "FOR UPDATE"
             ),
           %Application{active: true, push_project_id: project_id} when is_binary(project_id) <-
             Repo.get(Application, session.app_id) do
        token_hash = :crypto.hash(:sha256, token)

        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
          "rustore:" <> project_id
        ])

        Repo.delete_all(
          from d in Device,
            where:
              d.project_id == ^project_id and d.token_hash == ^token_hash and
                d.session_id != ^session.id
        )

        Repo.insert!(
          %Device{
            session_id: session.id,
            project_id: project_id,
            push_token: token,
            token_hash: token_hash,
            allowed: allowed
          },
          log: false,
          conflict_target: [:session_id],
          on_conflict: {:replace, [:project_id, :push_token, :token_hash, :allowed, :updated_at]}
        )
      else
        _ -> Repo.rollback(:not_available)
      end
    end)
  end

  def put(_session, _token, _allowed), do: {:error, :invalid_device}

  def delete(%Session{id: id}) do
    Repo.delete_all(from d in Device, where: d.session_id == ^id)
    :ok
  end

  def invalidate(%Device{session_id: id, token_hash: hash}) do
    Repo.delete_all(from d in Device, where: d.session_id == ^id and d.token_hash == ^hash)
    :ok
  end

  def for_session(session_id, client_id) do
    Repo.one(from d in available(client_id), where: d.session_id == ^session_id)
  end

  def for_client(client_id), do: Repo.all(available(client_id))

  defp available(client_id) do
    now = DateTime.utc_now(:second)
    fresh_after = DateTime.add(now, -@max_staleness)

    from d in Device,
      join: s in assoc(d, :session),
      join: a in assoc(s, :app),
      join: c in assoc(s, :client),
      where:
        d.allowed and d.updated_at > ^fresh_after and a.active and
          a.push_project_id == d.project_id and s.client_id == ^client_id and
          is_nil(s.revoked_at) and s.expires_at > ^now and c.status == :active and
          is_nil(c.deleted_at)
  end
end
