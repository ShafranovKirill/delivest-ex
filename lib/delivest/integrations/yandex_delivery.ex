defmodule Delivest.Integrations.YandexDelivery do
  @behaviour Delivest.Couriers.Provider

  import Ecto.Query

  require Logger

  alias Delivest.{Couriers, DeliveryMeasurement, Identity, Push, Repo}
  alias Delivest.Couriers.Delivery
  alias Delivest.Identity.Branch
  alias Delivest.Integrations.Journal, as: RequestJournal
  alias Delivest.Integrations.Journal.Mask
  alias Delivest.Integrations.{Error, Poller, StaffAccess}
  alias Delivest.Integrations.YandexDelivery.{Api, Claim, ClaimLookupWorker, Journal, Settings}
  alias Delivest.Oms.{Order, OrderFlow, Orders}
  alias Delivest.Oms.Orders.Notifier

  @searching ~w(new estimating ready_for_approval accepted performer_lookup performer_draft)
  @assigned ~w(performer_found pickup_arrived ready_for_pickup_confirmation)
  @picked_up ~w(pickuped delivery_arrived ready_for_delivery_confirmation pay_waiting delivered)
  @lost ~w(performer_not_found cancelled_by_taxi)
  @failed ~w(failed estimating_failed)
  @cancelled ~w(cancelled cancelled_with_payment cancelled_with_items_on_hands)
  @returning ~w(returning return_arrived ready_for_return_confirmation returned returned_finish)
  @final ["delivered_finish", "returned_finish" | @lost ++ @failed ++ @cancelled]
  @delivered ~w(delivered delivered_finish)
  @closed_without_replacement ["cancelled_with_items_on_hands" | @delivered]
  @release_after_cancel @final -- @closed_without_replacement
  @stale_seconds 60
  @create_retries 2
  @retry_pause 2_000

  @impl true
  def key, do: :yandex

  @impl true
  def name, do: "Яндекс Доставка"

  @impl true
  def health_check(%Settings{} = settings) do
    if StaffAccess.allowed?(:yandex_delivery) and Settings.configured?(settings),
      do: with({:ok, _journal} <- Api.journal(settings.token, nil), do: :ok),
      else: {:error, :not_configured}
  end

  @impl true
  def classify_error({:yandex_delivery, status, code}) when is_integer(status),
    do: Error.classify({:http_error, status, code})

  def classify_error(reason), do: Error.classify(reason)

  def settings(branch_id) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, %Branch{info: %{yandex_delivery: %Settings{} = settings}}} -> settings
      _other -> %Settings{}
    end
  end

  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  def update_settings(staff, branch_id, attrs) do
    previous = settings(branch_id)

    with {:ok, branch} <- Identity.get_branch(branch_id, preload: :info),
         {:ok, branch} <-
           Identity.update_integrations(staff, branch, %{"yandex_delivery" => attrs}) do
      settings = branch.info.yandex_delivery

      Delivest.Integrations.Health.invalidate_on_change(
        :yandex_delivery,
        branch_id,
        previous,
        settings,
        [:token, :contact_email]
      )

      {:ok, settings}
    else
      {:error, :info, changeset} ->
        {:error, Ecto.Changeset.get_change(changeset, :yandex_delivery)}

      {:error, _step, changeset} ->
        {:error, changeset}

      error ->
        error
    end
  end

  def state(status) when status in @searching, do: :searching
  def state(status) when status in @assigned, do: :assigned
  def state(status) when status in @picked_up, do: :picked_up
  def state("delivered_finish"), do: :delivered
  def state("returned_finish"), do: :returned_finished
  def state(status) when status in @lost, do: :lost
  def state(status) when status in @failed, do: :failed
  def state(status) when status in @cancelled, do: :cancelled
  def state(status) when status in @returning, do: :returning
  def state(_status), do: :searching

  @impl Delivest.Couriers.Provider
  def stale_report?(known, state, incoming) do
    case {known["provider_revision"], incoming["provider_revision"]} do
      {old, new} when is_integer(old) and is_integer(new) and old != new ->
        old > new

      _ ->
        known["status"]
        |> state()
        |> provider_stage()
        |> Kernel.>(provider_stage(state))
    end
  end

  defp provider_stage(:searching), do: 0
  defp provider_stage(:assigned), do: 1
  defp provider_stage(:picked_up), do: 2
  defp provider_stage(:returning), do: 4
  defp provider_stage(:returned_finished), do: 5
  defp provider_stage(_terminal), do: 3

  def returning?(%Delivery{provider: :yandex, details: %{"status" => status}}),
    do: status in @returning

  def returning?(_delivery), do: false

  @impl true
  def start(%Delivery{} = delivery, %Order{} = order) do
    RequestJournal.scope([branch_id: order.branch_id, order_id: order.id], fn ->
      create_claim(delivery, Repo.preload(order, [:client, items: :modifiers]))
    end)
  end

  defp create_claim(delivery, order) do
    with {:ok, branch} <- Identity.get_branch(order.branch_id, preload: :info),
         %Settings{} = settings <- configured(branch),
         {:ok, body} <- Claim.build(order, branch, settings),
         :ok <- ClaimLookupWorker.record_attempt(delivery, settings.token),
         {:ok, claim} <- create_with_retry(settings.token, delivery.id, body, @create_retries) do
      Poller.enqueue(__MODULE__.Poller, order.branch_id)
      {:ok, %{external_id: claim["id"], details: details(claim)}}
    else
      {:error, reason} = error ->
        if ambiguous?(reason) do
          ClaimLookupWorker.enqueue(delivery, order)
          {:ok, %{}}
        else
          error
        end

      other ->
        other
    end
  end

  defp create_with_retry(token, request_id, body, retries, previous_unknown \\ nil) do
    case Api.create(token, request_id, body) do
      {:ok, %{"id" => id}} = ok when is_binary(id) and byte_size(id) > 0 ->
        ok

      {:error, reason} ->
        if retries > 0 and ambiguous?(reason) do
          Process.sleep(retry_pause())
          create_with_retry(token, request_id, body, retries - 1, reason)
        else
          {:error, previous_unknown || reason}
        end

      {:ok, body} ->
        {:error, {:yandex_delivery, :unexpected, body}}
    end
  end

  def ambiguous?({:connection_error, _message, _reason}), do: true
  def ambiguous?({:yandex_delivery, status, _code}) when is_integer(status), do: status >= 500
  def ambiguous?({:yandex_delivery, :unexpected, _body}), do: true
  def ambiguous?(:claim_in_progress), do: true
  def ambiguous?(_reason), do: false

  defp retry_pause,
    do: Application.get_env(:delivest, :yandex_delivery_retry_pause, @retry_pause)

  def estimate(%Order{} = order) do
    RequestJournal.scope([branch_id: order.branch_id, order_id: order.id], fn ->
      with {:ok, branch} <- Identity.get_branch(order.branch_id, preload: :info),
           %Settings{} = settings <- configured(branch),
           {:ok, body} <- Claim.estimate(order, branch, settings),
           {:ok, response} <- Api.calculate(settings.token, body) do
        offer(response, order)
      else
        {:error, _reason} = error -> error
        other -> other
      end
    end)
  end

  defp offer(%{"offers" => [_ | _] = offers}, order) do
    offer = Enum.min_by(offers, &cents(&1["price"]["total_price"]))
    price = cents(offer["price"]["total_price"])

    {:ok,
     %{
       price: price,
       pickup_interval: offer["pickup_interval"],
       delivery_interval: offer["delivery_interval"],
       loss: max(price - (order.delivery_amount || 0), 0)
     }}
  end

  defp offer(_response, _order), do: {:error, :no_offers}

  defp cents(price) when is_binary(price) do
    {value, _rest} = Float.parse(price)
    round(value * 100)
  end

  defp cents(_price), do: 0

  @impl true
  def cancel(%Delivery{external_id: nil}), do: :ok

  def cancel(%Delivery{details: %{"status" => status}})
      when status in @release_after_cancel or status in @closed_without_replacement,
      do: cancellation_status(status)

  def cancel(%Delivery{} = delivery), do: cancel_with_approval(delivery, nil)

  def confirm_paid_cancel(%Delivery{details: %{"cancel_price" => price}} = delivery)
      when is_integer(price) and price > 0,
      do: cancel_with_approval(delivery, price)

  def confirm_paid_cancel(%Delivery{}), do: {:error, :courier_cancel_unconfirmed}

  defp cancel_with_approval(%Delivery{} = delivery, approved_price) do
    if StaffAccess.allowed?(:yandex_delivery),
      do:
        RequestJournal.scope([branch_id: delivery.branch_id, order_id: delivery.order_id], fn ->
          cancel_claim(delivery, approved_price)
        end),
      else: {:error, :disabled}
  end

  defp cancel_claim(%Delivery{external_id: claim_id} = delivery, approved_price) do
    with %Settings{token: token} = settings <- settings(delivery.branch_id),
         true <- Settings.configured?(settings),
         {:ok, %{"id" => ^claim_id, "status" => status, "version" => version}} <-
           Api.info(token, claim_id) do
      if status in @release_after_cancel or status in @closed_without_replacement,
        do: cancellation_status(status),
        else: request_cancel(token, claim_id, version, approved_price)
    else
      {:error, _reason} = error -> error
      _unexpected -> {:error, :courier_cancel_unconfirmed}
    end
  end

  defp request_cancel(token, claim_id, version, approved_price) do
    with {:ok, %{"cancel_state" => state} = info} <- Api.cancel_info(token, claim_id),
         :ok <- confirmed(state, info, approved_price),
         {:ok, %{"id" => ^claim_id, "status" => status}}
         when status in @release_after_cancel or status in @closed_without_replacement <-
           Api.cancel(token, claim_id, version, state) do
      cancellation_status(status)
    else
      {:error, {:yandex_delivery, _, "inappropriate_status"}} ->
        verify_cancel(token, claim_id)

      {:error, _reason} = error ->
        error

      _unexpected ->
        verify_cancel(token, claim_id)
    end
  end

  defp verify_cancel(token, claim_id) do
    case Api.info(token, claim_id) do
      {:ok, %{"id" => ^claim_id, "status" => status}} -> cancellation_status(status)
      _not_confirmed -> {:error, :courier_cancel_unconfirmed}
    end
  end

  defp cancellation_status(status) when status in @release_after_cancel, do: :ok

  defp cancellation_status(status) when status in @delivered,
    do: {:error, :courier_already_delivered}

  defp cancellation_status(_status), do: {:error, :courier_cancel_unconfirmed}

  defp confirmed("free", _info, _approved_price), do: :ok

  defp confirmed("paid", %{"price" => price}, approved_price) when is_binary(price) do
    case Float.parse(price) do
      {amount, ""} when amount > 0 ->
        current_price = round(amount * 100)
        if current_price == approved_price, do: :ok, else: {:error, {:paid_cancel, current_price}}

      _invalid ->
        {:error, :courier_cancel_unconfirmed}
    end
  end

  defp confirmed(_state, _info, _approved_price), do: {:error, :courier_cancel_unconfirmed}

  @impl true
  def order_ready(%Delivery{external_id: nil}), do: :ok
  def order_ready(%Delivery{details: %{"status" => status}}) when status in @final, do: :ok

  def order_ready(%Delivery{external_id: claim_id} = delivery) do
    if StaffAccess.allowed?(:yandex_delivery),
      do:
        RequestJournal.scope([branch_id: delivery.branch_id, order_id: delivery.order_id], fn ->
          case Api.set_point_ready(settings(delivery.branch_id).token, claim_id) do
            {:ok, _response} -> :ok
            {:error, {:yandex_delivery, _status, "inappropriate_status"}} -> :ok
            error -> error
          end
        end),
      else: {:error, :disabled}
  end

  def poll(branch_id) do
    if StaffAccess.allowed?(:yandex_delivery), do: poll_enabled(branch_id), else: :done
  end

  defp poll_enabled(branch_id) do
    settings = settings(branch_id)
    ClaimLookupWorker.resume_pending(branch_id)

    case active(branch_id) do
      [] ->
        :done

      deliveries ->
        if Settings.configured?(settings),
          do:
            RequestJournal.scope([branch_id: branch_id], fn ->
              poll(branch_id, settings, deliveries)
            end),
          else: :done
    end
  end

  defp poll(branch_id, settings, deliveries) do
    journal = Repo.get(Journal, branch_id) || %Journal{branch_id: branch_id}

    with {:ok, %{"cursor" => cursor} = response} <- Api.journal(settings.token, journal.cursor) do
      changed = response |> Map.get("events", []) |> MapSet.new(& &1["claim_id"])

      deliveries
      |> Enum.filter(&(MapSet.member?(changed, &1.external_id) or stale?(&1)))
      |> Enum.each(&sync(&1, settings))

      journal |> Ecto.Changeset.change(cursor: cursor) |> Repo.insert_or_update!()
      if active(branch_id) == [], do: :done, else: :more
    end
  end

  def sync(%Delivery{} = delivery, %Settings{} = settings) do
    if StaffAccess.allowed?(:yandex_delivery),
      do:
        RequestJournal.scope([branch_id: delivery.branch_id, order_id: delivery.order_id], fn ->
          sync_claim(delivery, settings)
        end),
      else: {:error, :disabled}
  end

  defp sync_claim(%Delivery{external_id: claim_id} = delivery, %Settings{token: token}) do
    with {:ok, %{"status" => status} = claim} <- Api.info(token, claim_id) do
      if status == "ready_for_approval" and active_order?(delivery.order_id),
        do: accept(token, claim)

      details =
        claim
        |> details()
        |> Map.merge(courier_details(token, claim, delivery.details))
        |> Map.merge(point_eta(token, claim))

      if status == "delivered_finish",
        do: report_finished_claim(delivery, claim, details),
        else: Couriers.report(delivery, state(status), details)
    else
      {:error, reason} = error ->
        Logger.warning(
          "delivery #{delivery.id}: yandex claim sync failed (#{inspect(Mask.reason(reason))})"
        )

        error
    end
  end

  defp report_finished_claim(delivery, claim, details) do
    Notifier.with_commit_notifications(fn -> finish_claim(delivery, claim, details) end)
    |> case do
      {:ok, updated} -> Couriers.publish_report(updated)
      error -> error
    end
  end

  defp finish_claim(delivery, claim, details) do
    Repo.transaction(fn ->
      case Couriers.report(delivery, :delivered, details) do
        {:ok, %Delivery{status: :delivered, details: %{"status" => "delivered_finish"}} = updated} ->
          case record_actual(delivery, claim) do
            {:error, reason} -> Repo.rollback(reason)
            _ -> updated
          end

        {:ok, updated} ->
          updated

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  defp record_actual(delivery, claim) do
    order = Repo.get(Order, delivery.order_id)
    points = if is_list(claim["route_points"]), do: claim["route_points"], else: []

    destination =
      Enum.find(points, fn point ->
        is_map(point) and point["type"] == "destination" and
          point["external_order_id"] == (order && order.number)
      end)

    with %Order{} <- order,
         %{"id" => point_id, "visit_status" => "visited", "visited_at" => %{"actual" => actual}} <-
           destination,
         true <- is_binary(actual),
         {:ok, occurred_at, _offset} <- DateTime.from_iso8601(actual) do
      DeliveryMeasurement.record_provider_actual(
        delivery.order_id,
        :yandex_delivery,
        "#{delivery.external_id}:#{point_id}",
        occurred_at
      )
    else
      _ -> :no_verified_actual
    end
  end

  defp accept(token, %{"id" => claim_id, "version" => version}) do
    with {:error, reason} <- Api.accept(token, claim_id, version) do
      Logger.warning("yandex claim #{claim_id}: accept failed (#{inspect(Mask.reason(reason))})")
    end
  end

  defp active_order?(id) do
    case Repo.get(Order, id) do
      %Order{} = order -> OrderFlow.active?(order)
      nil -> false
    end
  end

  defp details(claim) do
    %{
      "status" => claim["status"],
      "provider_revision" => claim["revision"],
      "provider_updated_ts" => claim["updated_ts"],
      "price" => price(claim["pricing"]),
      "eta" => claim["eta"],
      "performer" => performer(claim["performer_info"]),
      "synced_at" => DateTime.to_iso8601(DateTime.utc_now())
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp courier_details(token, %{"status" => status} = claim, known)
       when status in @assigned or status in @picked_up do
    performer = performer(claim["performer_info"])

    if performer == known["performer"] and known["phone"],
      do: Map.take(known, ["phone", "tracking_url"]),
      else: %{"phone" => phone(token, claim), "tracking_url" => tracking_url(token, claim)}
  end

  defp courier_details(_token, _claim, known), do: Map.take(known, ["phone", "tracking_url"])

  defp point_eta(token, %{"id" => claim_id, "status" => status})
       when status in @assigned or status in @picked_up do
    with {:ok, %{"route_points" => points}} <- Api.points_eta(token, claim_id),
         %{"visited_at" => %{"expected" => expected}} when is_binary(expected) <-
           points
           |> Enum.filter(&(&1["visit_status"] == "pending"))
           |> Enum.min_by(& &1["visit_order"], fn -> nil end) do
      %{"point_eta" => expected}
    else
      _other -> %{}
    end
  end

  defp point_eta(_token, _claim), do: %{}

  defp phone(token, %{"id" => claim_id} = claim) do
    with %{"id" => point_id} <- point(claim, "source"),
         {:ok, %{"phone" => phone} = response} <- Api.courier_phone(token, claim_id, point_id) do
      if response["ext"] in [nil, ""], do: phone, else: "#{phone},,#{response["ext"]}"
    else
      _other -> nil
    end
  end

  defp tracking_url(token, %{"id" => claim_id}) do
    with {:ok, %{"route_points" => points}} <- Api.tracking_links(token, claim_id),
         %{"sharing_link" => link} <- Enum.find(points, &(&1["type"] == "destination")) do
      link
    else
      _other -> nil
    end
  end

  defp point(%{"route_points" => points}, type) when is_list(points),
    do: Enum.find(points, &(&1["type"] == type))

  defp point(_claim, _type), do: nil

  defp performer(%{"courier_name" => name} = info) do
    car =
      Enum.reject([info["car_model"], info["car_color"], info["car_number"]], &(&1 in [nil, ""]))

    %{"name" => name, "car" => if(car != [], do: Enum.join(car, ", "))}
  end

  defp performer(_info), do: nil

  defp price(%{"final_price" => price}) when is_binary(price), do: price
  defp price(%{"offer" => %{"price" => price}}) when is_binary(price), do: price
  defp price(_pricing), do: nil

  defp configured(%Branch{info: %{yandex_delivery: %Settings{} = settings}}) do
    if StaffAccess.allowed?(:yandex_delivery) and Settings.configured?(settings),
      do: settings,
      else: {:error, :not_configured}
  end

  defp configured(_branch), do: {:error, :not_configured}

  def settle_claim_payment(
        %Order{payment_method: :cash} = order,
        %Delivery{external_id: id} = delivery
      )
      when is_binary(id) do
    if OrderFlow.active?(order) and Delivery.active?(delivery), do: switch_to_card(order)
  end

  def settle_claim_payment(_order, _delivery), do: :ok

  defp switch_to_card(order) do
    case Orders.update_payment_method(order, %{"payment_method" => "card_offline"}) do
      {:ok, _order} ->
        Push.notify_note(order, :card_only)

      {:error, reason} ->
        Logger.warning("order #{order.number}: cash to card switch failed (#{inspect(reason)})")
    end
  end

  defp stale?(%Delivery{details: %{"synced_at" => synced_at}}) do
    case DateTime.from_iso8601(synced_at) do
      {:ok, at, _offset} -> DateTime.diff(DateTime.utc_now(), at) >= @stale_seconds
      _error -> true
    end
  end

  defp stale?(_delivery), do: true

  def active(branch_id) do
    Delivery
    |> where([d], d.branch_id == ^branch_id and d.provider == :yandex)
    |> where([d], d.status in ^Delivery.active() and not is_nil(d.external_id))
    |> Repo.all()
  end

  def active_branches do
    if StaffAccess.allowed?(:yandex_delivery) do
      Delivery
      |> where([d], d.provider == :yandex)
      |> where(
        [d],
        d.status in ^Delivery.active() or
          (is_nil(d.external_id) and fragment("?->>'lookup' = 'true'", d.details))
      )
      |> distinct(true)
      |> select([d], d.branch_id)
      |> Repo.all()
    else
      []
    end
  end
end
