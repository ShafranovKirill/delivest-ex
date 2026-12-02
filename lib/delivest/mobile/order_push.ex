defmodule Delivest.Mobile.OrderPush do
  use Oban.Worker, queue: :notifications, max_attempts: 3
  import Ecto.Query

  alias Delivest.Identity.Branch
  alias Delivest.Mobile.{Application, Devices, OrderPushDelivery, Rustore}
  alias Delivest.Oms.Order
  alias Delivest.Repo

  def enqueue(%Order{id: order_id}, event_id) do
    now = DateTime.utc_now(:second)

    Repo.transaction(fn ->
      case Repo.insert_all(
             OrderPushDelivery,
             [
               %{
                 event_id: event_id,
                 order_id: order_id,
                 status: "queued",
                 inserted_at: now,
                 updated_at: now
               }
             ],
             on_conflict: :nothing
           ) do
        {0, _} ->
          :ok

        {1, _} ->
          case Oban.insert(new(%{event_id: event_id})) do
            {:ok, _job} -> :ok
            {:error, reason} -> Repo.rollback(reason)
          end
      end
    end)
    |> case do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"event_id" => event_id}, attempt: attempt, max_attempts: max}) do
    case Repo.update_all(
           from(d in OrderPushDelivery, where: d.event_id == ^event_id and d.status == "queued"),
           set: [status: "unknown"]
         ) do
      {0, _} ->
        :ok

      {1, _} ->
        delivery = Repo.get!(OrderPushDelivery, event_id)
        finish(delivery, send_update(delivery), attempt < max)
    end
  end

  defp send_update(delivery) do
    with %Order{deleted_at: nil} = order <- Repo.get(Order, delivery.order_id),
         %Application{active: true} = app <- Repo.get(Application, order.mobile_app_id),
         %Branch{slug: slug} <- Repo.get(Branch, order.branch_id),
         %Delivest.Mobile.Device{} = device <-
           Devices.for_session(order.mobile_session_id, order.client_id) do
      url = "https://#{app.links_domain}/mobile/orders/#{slug}/#{order.id}"

      result =
        Rustore.send(device, %{
          notification_id: delivery.event_id,
          session_id: device.session_id,
          url: url,
          type: "order_status"
        })

      if result == :unregistered, do: Devices.invalidate(device)
      result
    else
      _ -> :skipped
    end
  end

  defp finish(delivery, :rate_limited, true) do
    set_status(delivery, "queued")
    {:error, :rate_limited}
  end

  defp finish(delivery, result, _can_retry) do
    set_status(delivery, Atom.to_string(result))
    :ok
  end

  defp set_status(delivery, status) do
    delivery |> Ecto.Changeset.change(status: status) |> Repo.update!()
  end
end
