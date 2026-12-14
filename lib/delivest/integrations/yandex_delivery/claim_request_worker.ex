defmodule Delivest.Integrations.YandexDelivery.ClaimRequestWorker do
  use Oban.Worker,
    queue: :events,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:delivery_id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias Delivest.Couriers
  alias Delivest.Integrations.StaffAccess

  def enqueue(delivery_id), do: %{delivery_id: delivery_id} |> new() |> Oban.insert()

  @impl true
  def timeout(_job), do: :timer.minutes(2)

  @impl true
  def perform(%Oban.Job{args: %{"delivery_id" => id}}) do
    if StaffAccess.allowed?(:yandex_delivery),
      do: Couriers.request_yandex_search(id),
      else: {:snooze, 300}
  end
end
