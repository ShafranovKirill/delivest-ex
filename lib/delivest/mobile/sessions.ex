defmodule Delivest.Mobile.Sessions do
  import Ecto.Query

  alias Delivest.Mobile.{Application, Device, Session}
  alias Delivest.{Identity, Repo}
  alias DelivestWeb.Endpoint

  @access_ttl 900
  @session_ttl 60 * 24 * 60 * 60
  @retry_ttl 120
  @salt "android client access v1"

  def open(%Application{} = app, client_id, installation_id) do
    token = encode(:crypto.strong_rand_bytes(32))
    now = now()

    Repo.transaction(fn ->
      lock_installation(app.app_id, installation_id)

      old_sessions =
        from(s in Session,
          where:
            s.app_id == ^app.app_id and s.installation_id == ^installation_id and
              is_nil(s.revoked_at)
        )

      Repo.update_all(old_sessions, set: [revoked_at: now])

      Repo.delete_all(
        from d in Device,
          where:
            d.session_id in subquery(
              from s in Session,
                where: s.app_id == ^app.app_id and s.installation_id == ^installation_id,
                select: s.id
            )
      )

      session =
        Repo.insert!(%Session{
          app_id: app.app_id,
          client_id: client_id,
          installation_id: installation_id,
          refresh_hash: digest(token),
          expires_at: DateTime.add(now, @session_ttl)
        })

      tokens(session, token)
    end)
  end

  def authenticate(%Application{app_id: app_id}, token) do
    now = now()

    with {:ok, id} <- Phoenix.Token.verify(Endpoint, @salt, token, max_age: @access_ttl),
         %Session{} = session <- Repo.one(active_query(id, app_id, now)),
         {:ok, client} <- Identity.fetch_authenticated_client(session.client_id) do
      {:ok, client, session}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def order_socket_active?(%{
        session_id: id,
        app_id: app_id,
        client_id: client_id,
        installation_id: installation_id
      }) do
    query =
      from s in active_query(id, app_id, now()),
        join: app in assoc(s, :app),
        where: app.active and s.client_id == ^client_id and s.installation_id == ^installation_id

    Repo.exists?(query) and match?({:ok, _}, Identity.fetch_authenticated_client(client_id))
  end

  def refresh(%Application{app_id: app_id}, refresh_token, rotation_id) do
    with {:ok, id, secret} <- split_token(refresh_token),
         {:ok, rotation_id} <- Ecto.UUID.cast(rotation_id) do
      now = now()

      Repo.transaction(fn ->
        with %Session{} = session <-
               Repo.one(from s in active_query(id, app_id, now), lock: "FOR UPDATE"),
             {:ok, client} <- Identity.fetch_authenticated_client(session.client_id) do
          {client, rotate(session, secret, rotation_id, now)}
        else
          _ -> Repo.rollback(:unauthorized)
        end
      end)
    else
      _ -> {:error, :unauthorized}
    end
  end

  def logout(%Application{app_id: app_id}, token) do
    with {:ok, id, secret} <- split_token(token) do
      now = now()

      Repo.transaction(fn ->
        session =
          Repo.one(
            from s in Session, where: s.id == ^id and s.app_id == ^app_id, lock: "FOR UPDATE"
          )

        cond do
          is_nil(session) ->
            Repo.rollback(:unauthorized)

          logout_secret?(session, digest(secret)) ->
            if is_nil(session.revoked_at) do
              update!(session, revoked_at: now)
              Delivest.Mobile.Devices.delete(session)
            end

            :ok

          true ->
            Repo.rollback(:unauthorized)
        end
      end)
    end
  end

  defp logout_secret?(session, hash) do
    Plug.Crypto.secure_compare(session.refresh_hash, hash) or
      (is_binary(session.previous_hash) and
         Plug.Crypto.secure_compare(session.previous_hash, hash))
  end

  defp rotate(session, secret, rotation_id, now) do
    hash = digest(secret)
    next = encode(:crypto.mac(:hmac, :sha256, secret, "delivest/refresh/" <> rotation_id))

    cond do
      session.rotation_id != rotation_id and
          Plug.Crypto.secure_compare(session.refresh_hash, hash) ->
        updated =
          update!(session,
            refresh_hash: digest(next),
            previous_hash: hash,
            rotation_id: rotation_id,
            rotated_at: now
          )

        tokens(updated, next)

      (session.rotation_id == rotation_id and session.previous_hash) &&
        DateTime.diff(now, session.rotated_at) <= @retry_ttl &&
          Plug.Crypto.secure_compare(session.previous_hash, hash) ->
        tokens(session, next)

      true ->
        Repo.rollback(:unauthorized)
    end
  end

  defp active_query(id, app_id, now) do
    from s in Session,
      where: s.id == ^id and s.app_id == ^app_id and is_nil(s.revoked_at) and s.expires_at > ^now
  end

  defp lock_installation(app_id, installation_id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "mobile-session:" <> app_id <> ":" <> installation_id
    ])
  end

  defp tokens(session, secret) do
    %{
      access_token: Phoenix.Token.sign(Endpoint, @salt, session.id),
      refresh_token: session.id <> "." <> secret,
      expires_in: @access_ttl
    }
  end

  defp split_token(<<id::binary-size(36), ".", secret::binary-size(43)>>) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, <<_::256>>} <- Base.url_decode64(secret, padding: false) do
      {:ok, id, secret}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp split_token(_), do: {:error, :unauthorized}
  defp digest(secret), do: :crypto.hash(:sha256, secret)
  defp encode(value), do: Base.url_encode64(value, padding: false)
  defp now, do: DateTime.utc_now(:second)
  defp update!(session, changes), do: session |> Ecto.Changeset.change(changes) |> Repo.update!()
end
