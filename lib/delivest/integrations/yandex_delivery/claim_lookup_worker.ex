defmodule Delivest.Integrations.YandexDelivery.ClaimLookupWorker do
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:delivery_id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  import Ecto.Query
  require Logger

  alias Delivest.{Couriers, Repo}
  alias Delivest.Couriers.Delivery
  alias Delivest.Integrations.{Journal, Poller, StaffAccess, YandexDelivery}
  alias Delivest.Integrations.YandexDelivery.{Api, ClaimRequestWorker, Settings}
  alias Delivest.Oms.Order

  @pause 30
  @window 300
  @review_pause 300

  def record_attempt(%Delivery{} = delivery, token) do
    details =
      delivery.details
      |> Map.delete("create_pending")
      |> Map.merge(%{"lookup" => true, "lookup_token" => fingerprint(token)})

    pending =
      from d in Delivery,
        where:
          d.id == ^delivery.id and d.status == :searching and is_nil(d.external_id) and
            fragment("?->>'lookup_token' IS NULL", d.details)

    case Repo.update_all(pending, set: [details: details]) do
      {1, _} ->
        :ok

      {0, _} ->
        case Repo.get(Delivery, delivery.id) do
          %Delivery{external_id: nil, details: %{"lookup_token" => _token}} ->
            {:error, :claim_in_progress}

          _missing_or_settled ->
            {:error, :not_available}
        end
    end
  end

  def enqueue(%Delivery{} = delivery, order) do
    if StaffAccess.allowed?(:yandex_delivery) do
      enqueue_lookup(delivery.id, order.number, System.os_time(:second))
    else
      {:error, :disabled}
    end
  end

  def resume_pending(branch_id) do
    # The branch poller also runs from cron. Recover an attempt whose initial
    # job was never inserted, or whose previous worker was discarded.
    older_than = DateTime.add(DateTime.utc_now(), -window(), :second)

    Repo.all(
      from d in Delivery,
        join: o in Order,
        on: o.id == d.order_id,
        where:
          d.branch_id == ^branch_id and d.provider == :yandex and is_nil(d.external_id) and
            d.inserted_at <= ^older_than and
            (d.status == :searching or
               (d.status == :picked_up and fragment("?->>'manual_pickup' = 'true'", d.details)) or
               fragment("?->>'lookup' = 'true'", d.details)),
        select: {d.id, o.number, d.inserted_at, d.details}
    )
    |> Enum.each(fn
      {id, _number, _started_at, %{"create_pending" => true}} ->
        ClaimRequestWorker.enqueue(id)

      {id, number, started_at, _details} ->
        enqueue_lookup(id, number, DateTime.to_unix(started_at))
    end)
  end

  defp enqueue_lookup(id, number, started_at) do
    %{delivery_id: id, number: number, started_at: started_at}
    |> new(schedule_in: pause())
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"delivery_id" => id, "number" => number, "started_at" => started}
      }) do
    if StaffAccess.allowed?(:yandex_delivery),
      do: perform_enabled(id, number, started),
      else: {:cancel, :disabled}
  end

  defp perform_enabled(id, number, started) do
    case Repo.get(Delivery, id) do
      %Delivery{provider: :yandex, external_id: nil, status: :searching} = delivery ->
        lookup(delivery, number, started)

      %Delivery{provider: :yandex, external_id: nil, details: %{"lookup" => true}} = delivery ->
        lookup(delivery, number, started)

      %Delivery{
        provider: :yandex,
        external_id: nil,
        status: :picked_up,
        details: %{"manual_pickup" => true}
      } = delivery ->
        lookup(delivery, number, started)

      _other ->
        :ok
    end
  end

  defp lookup(delivery, number, started) do
    settings = YandexDelivery.settings(delivery.branch_id)
    stored_token = delivery.details["lookup_token"]

    if Repo.exists?(from o in Order, where: o.id == ^delivery.order_id and o.number == ^number) and
         Settings.configured?(settings) and
         (is_nil(stored_token) or fingerprint(settings.token) == stored_token) do
      result =
        Journal.scope([branch_id: delivery.branch_id, order_id: delivery.order_id], fn ->
          Api.search(settings.token, number)
        end)

      handle_result(delivery, result, number, started)
    else
      retry_or_review(delivery, started)
    end
  end

  defp handle_result(delivery, {:ok, %{"claims" => [%{"id" => id} = claim]}}, number, started)
       when is_binary(id) and byte_size(id) > 0 do
    in_use? =
      Repo.exists?(from d in Delivery, where: d.provider == :yandex and d.external_id == ^id)

    if in_use? or delivery.details["lookup_multiple"] == true or
         not matching_number?(claim, number),
       do: retry_or_review(delivery, started),
       else: attach(delivery, id)
  end

  defp handle_result(delivery, {:ok, %{"claims" => []}}, _number, started) do
    if expired?(started) and is_binary(delivery.details["lookup_token"]) and
         delivery.details["lookup_multiple"] != true do
      case Couriers.close_missing_yandex_claim(delivery, :confirmed_empty) do
        {:ok, _delivery} -> :ok
        error -> error
      end
    else
      retry_or_review(delivery, started)
    end
  end

  defp handle_result(delivery, {:ok, %{"claims" => [_, _ | _]}}, _number, _started),
    do: review(delivery, %{"lookup_multiple" => true})

  defp handle_result(delivery, _unknown, _number, started), do: retry_or_review(delivery, started)

  defp matching_number?(claim, number) do
    case claim["route_points"] do
      nil ->
        true

      points when is_list(points) ->
        Enum.all?(points, fn
          %{"type" => "destination", "external_order_id" => external} -> external == number
          %{} -> true
          _malformed -> false
        end)

      _malformed ->
        false
    end
  end

  defp under_lock(delivery, fun) do
    Repo.transaction(fn ->
      order = Repo.one!(from o in Order, where: o.id == ^delivery.order_id, lock: "FOR UPDATE")

      case Repo.one(from d in Delivery, where: d.id == ^delivery.id, lock: "FOR UPDATE") do
        %Delivery{provider: :yandex, external_id: nil} = current ->
          if Delivery.active?(current) or current.details["lookup"] == true,
            do: fun.(current, order)

        _closed ->
          nil
      end
    end)
  end

  defp attach(delivery, claim_id) do
    {:ok, updated} =
      under_lock(delivery, fn current, order ->
        details =
          if Delivery.active?(current) do
            Map.drop(current.details, [
              "create_pending",
              "lookup",
              "lookup_review",
              "lookup_token"
            ])
          else
            # The order stopped waiting for a courier locally. Record the
            # provider claim for review without letting the poller accept it.
            Map.put(current.details, "lookup_review", true)
          end

        updated =
          current
          |> Delivery.provider_changeset(%{external_id: claim_id, details: details})
          |> Repo.update!()

        YandexDelivery.settle_claim_payment(order, updated)
        updated
      end)

    if updated do
      Couriers.publish_report(updated)

      if Delivery.active?(updated),
        do: start_polling(updated),
        else: Logger.warning("delivery #{delivery.id}: Yandex claim found after local close")
    end

    :ok
  end

  defp start_polling(delivery) do
    Poller.enqueue(YandexDelivery.Poller, delivery.branch_id)

    if match?(%Order{status: :ready}, Repo.get(Order, delivery.order_id)),
      do: YandexDelivery.order_ready(delivery)
  end

  defp retry_or_review(delivery, started) do
    if expired?(started), do: review(delivery, %{}), else: {:snooze, pause()}
  end

  defp review(delivery, attributes) do
    {:ok, updated} =
      under_lock(delivery, fn current, _order ->
        details = current.details |> Map.put("lookup_review", true) |> Map.merge(attributes)

        if details != current.details do
          current |> Delivery.provider_changeset(%{details: details}) |> Repo.update!()
        end
      end)

    if updated do
      Logger.warning("delivery #{delivery.id}: Yandex claim requires reconciliation")
      Couriers.publish_report(updated)
    end

    {:snooze, @review_pause}
  end

  defp fingerprint(token), do: :sha256 |> :crypto.hash(token) |> Base.encode16(case: :lower)

  defp expired?(started), do: System.os_time(:second) - started >= window()
  defp pause, do: Application.get_env(:delivest, :yandex_delivery_lookup_pause, @pause)
  defp window, do: Application.get_env(:delivest, :yandex_delivery_lookup_window, @window)
end
