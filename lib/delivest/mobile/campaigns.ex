defmodule Delivest.Mobile.Campaigns do
  import Ecto.Query

  alias Delivest.Mobile.{CampaignOpen, Session}
  alias Delivest.Notifications.{Intent, NativeDelivery, Notification}
  alias Delivest.{Notifications, Repo}

  @openable_statuses ~w(accepted inflight unknown)
  @maximum_window_days 7

  def open(client_id, identifier, mobile_session) do
    now = DateTime.utc_now(:microsecond)

    with {:ok, id} <- Ecto.UUID.cast(identifier),
         %Notification{} = notice <- delivered_notice(client_id, id, mobile_session, now),
         true <- Notifications.current_source?(notice, :show) do
      expires_at =
        Enum.min([notice.expires_at, DateTime.add(now, @maximum_window_days, :day)], DateTime)

      Repo.insert_all(
        CampaignOpen,
        [
          %{
            notification_id: id,
            client_id: client_id,
            branch_id: notice.branch_id,
            opened_at: now,
            expires_at: expires_at
          }
        ],
        on_conflict: :nothing
      )

      {:ok, notice.cta}
    else
      _ -> {:error, :not_found}
    end
  end

  def landing_branch(id) do
    now = DateTime.utc_now(:microsecond)

    Repo.one(
      from n in Notification,
        join: b in assoc(n, :branch),
        where: n.id == ^id and n.expires_at > ^now and b.is_active and is_nil(b.deleted_at),
        select: b.slug
    )
  end

  def recent_open(nil, _branch_id, _at), do: nil

  def recent_open(client_id, branch_id, at) do
    Repo.one(
      from o in CampaignOpen,
        where:
          o.client_id == ^client_id and o.branch_id == ^branch_id and
            o.opened_at <= ^at and o.expires_at > ^at,
        order_by: [desc: o.opened_at, desc: o.notification_id],
        limit: 1,
        select: o.notification_id
    )
  end

  defp delivered_notice(client_id, id, mobile_session, now) do
    query =
      from n in Notification,
        join: i in Intent,
        on: i.notification_id == n.id and i.channel == "native_push",
        join: d in NativeDelivery,
        on: d.intent_id == i.id and d.status in ^@openable_statuses,
        where: n.id == ^id and n.client_id == ^client_id and n.expires_at > ^now,
        limit: 1

    query =
      case mobile_session do
        %Session{id: session_id} -> where(query, [_n, _i, d], d.session_id == ^session_id)
        nil -> query
      end

    Repo.one(query)
  end
end
