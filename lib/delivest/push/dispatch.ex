defmodule Delivest.Push.Dispatch do
  import Ecto.Query

  require Logger

  alias Delivest.Couriers
  alias Delivest.Oms.{Order, OrderFlow}
  alias Delivest.Push.{OrderMessage, Subscription}
  alias Delivest.Repo

  @before_pickup [:accepted, :preparing, :ready]
  @lease_seconds 60
  @retry_delay 5
  @request_options [
    retry: false,
    finch: [
      conn_opts: [transport_opts: [timeout: 5_000]],
      pool_timeout: 5_000,
      receive_timeout: 10_000,
      request_timeout: 10_000
    ]
  ]

  def run(order_id) do
    ids = order_id |> subscriptions_query() |> select([s], s.id) |> Repo.all()
    results = Enum.map(ids, &notify(&1, order_id))

    cond do
      :busy in results -> {:snooze, @retry_delay}
      Enum.any?(results, &match?({:error, _reason}, &1)) -> {:error, :push_failed}
      true -> finish(order_id)
    end
  end

  defp notify(id, order_id) do
    claim = subscription_query(id, order_id)
    now = DateTime.utc_now()
    token = Ecto.UUID.generate()

    available =
      from s in claim, where: is_nil(s.push_lease_until) or s.push_lease_until <= ^now

    case Repo.update_all(available,
           set: [push_lease_token: token, push_lease_until: lease_until(now)]
         ) do
      {1, _} -> notify_claimed(where(claim, [s], s.push_lease_token == ^token), order_id)
      {0, _} -> if Repo.exists?(claim), do: :busy, else: :ok
    end
  end

  defp notify_claimed(claim, order_id) do
    with :ok <- notify_type(claim, order_id, :status), do: notify_type(claim, order_id, :courier)
  after
    Repo.update_all(claim, set: [push_lease_token: nil, push_lease_until: nil])
  end

  defp notify_type(claim, order_id, type) do
    with %Subscription{} = subscription <- Repo.one(claim),
         %Order{} = order <- Repo.get(Order, order_id) do
      order = Repo.preload(order, deliveries: :courier)
      contact = Couriers.contact(order)
      deliver(claim, subscription, order, message(type, subscription, order, contact))
    else
      nil -> :ok
    end
  end

  defp message(:status, subscription, order, contact) do
    status = to_string(order.status)

    if OrderMessage.notified?(order.status) and subscription.notified_status != status do
      {:notified_status, status,
       OrderMessage.build(order, order.status, contact, subscription.locale)}
    end
  end

  defp message(:courier, subscription, order, %{name: name} = contact) do
    if order.status in @before_pickup and subscription.notified_courier != name do
      {:notified_courier, name, OrderMessage.courier(order, contact, subscription.locale)}
    end
  end

  defp message(:courier, _subscription, _order, nil), do: nil

  defp deliver(_claim, _subscription, _order, nil), do: :ok

  defp deliver(claim, subscription, order, {field, value, message}) do
    claim =
      where(claim, [s], s.p256dh == ^subscription.p256dh and s.auth == ^subscription.auth)

    case Repo.update_all(claim, set: [push_lease_until: lease_until(DateTime.utc_now())]) do
      {1, _} -> send_claimed(claim, subscription, order, field, value, message)
      {0, _} -> :busy
    end
  end

  defp send_claimed(claim, subscription, order, field, value, message) do
    event_key = :erlang.term_to_binary({order.id, field, value})
    id = :sha256 |> :crypto.hash(event_key) |> Base.url_encode64(padding: false)
    message = Map.put(message, :id, id)

    case Delivest.Notifications.deliver_push(
           subscription,
           message,
           :transactional,
           @request_options
         ) do
      :ok ->
        saved(Repo.update_all(claim, set: [{field, value}]))

      :expired ->
        saved(Repo.delete_all(claim))

      {:error, reason} = error ->
        Logger.warning(
          "push to #{URI.parse(subscription.endpoint).host} failed: #{inspect(reason)}"
        )

        error
    end
  end

  defp saved({1, _}), do: :ok
  defp saved({0, _}), do: :busy

  defp lease_until(now), do: DateTime.add(now, @lease_seconds, :second)

  defp finish(order_id) do
    with %Order{status: status} <- Repo.get(Order, order_id),
         true <- status in OrderFlow.final() do
      # A newer final state may have appeared while an older job was sending.
      order_id
      |> subscriptions_query()
      |> where([s], s.notified_status == ^to_string(status))
      |> Repo.delete_all()
    end

    :ok
  end

  defp subscription_query(id, order_id),
    do: where(subscriptions_query(order_id), [s], s.id == ^id)

  defp subscriptions_query(order_id), do: from(s in Subscription, where: s.order_id == ^order_id)
end
