defmodule Delivest.DeliveryMeasurement do
  @moduledoc """
  Explicit delivery facts. No order deadline, cook_by, generic completion or
  provider polling time is inferred to be a customer promise or handover.

  Quality readers use initial_promised_delivery_at and delivered_at only.
  promised_delivery_at is the current customer-facing commitment.
  """
  import Ecto.Query

  alias Delivest.{Identity, Repo}
  alias Delivest.Couriers.DeliveryEvidence
  alias Delivest.Identity.Staff
  alias Delivest.Oms.Order
  alias Delivest.Oms.Orders.DeliveryFacts
  alias Delivest.Oms.Orders.Notifier
  alias Delivest.DeliveryMeasurement.{ActualEvent, PromiseHistory}

  @promise_statuses [:accepted, :preparing, :ready]
  @provider_sources [:yandex_delivery]

  def confirm_promise(staff, branch_id, order_id, promised_at, reason \\ nil)

  def confirm_promise(
        %Staff{} = staff,
        branch_id,
        order_id,
        %DateTime{} = promised_at,
        reason
      ) do
    with :ok <- Identity.authorize(staff, "orders.update", branch_id),
         :ok <- utc?(promised_at) do
      Repo.transaction(fn ->
        order = lock_order!(order_id)
        assert_branch!(order, branch_id)

        unless Identity.authorize_fresh(staff, "orders.update", branch_id) == :ok,
          do: Repo.rollback(:forbidden)

        unless order.fulfillment_type == :delivery and order.status in @promise_statuses,
          do: Repo.rollback(:not_eligible)

        if order.promised_delivery_at &&
             DateTime.compare(order.promised_delivery_at, promised_at) == :eq do
          {order, false}
        else
          initial? = is_nil(order.initial_promised_delivery_at)
          reason = if is_binary(reason), do: String.trim(reason), else: ""

          if not initial? and reason == "", do: Repo.rollback(:reason_required)

          if DateTime.compare(promised_at, DateTime.utc_now()) == :lt,
            do: Repo.rollback(:past_promise)

          now = DateTime.utc_now()

          {:ok, _} =
            Repo.insert(%PromiseHistory{
              order_id: order.id,
              staff_id: staff.id,
              source: "staff",
              promised_at: promised_at,
              reason: if(initial?, do: nil, else: reason),
              recorded_at: now
            })

          {:ok, updated} = DeliveryFacts.promise(Repo, order, promised_at, initial?)
          {updated, true}
        end
      end)
      |> case do
        {:ok, {order, true}} ->
          Notifier.publish({:ok, order}, [:order, :updated])

        {:ok, {order, false}} ->
          {:ok,
           Repo.preload(order, [:client, items: :modifiers, deliveries: :courier], force: true)}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def confirm_promise(_, _, _, _, _), do: {:error, :invalid_promise}

  # Called only inside the successful courier status transaction. Never called
  # for a generic order completion or a provider status sync.
  def record_handover(repo, %Order{} = order, steps, {:courier, %Staff{id: courier_id}})
      when is_list(steps) do
    if Enum.any?(steps, fn {from, to} -> from == :delivering and to == :completed end) do
      delivery = DeliveryEvidence.staff_handover(repo, order.id, courier_id)

      if delivery do
        # A delivery ID is stable across retries; no newly generated dedupe key.
        source = "staff_handover"
        event_id = "staff_handover:#{delivery.id}"
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        if is_nil(repo.get_by(ActualEvent, source: source, event_id: event_id)) do
          {:ok, _} =
            repo.insert(%ActualEvent{
              order_id: order.id,
              event_id: event_id,
              source: source,
              occurred_at: now,
              received_at: now
            })
        end

        DeliveryFacts.actual(repo, order, now, now, source)
      else
        {:error, :handover_without_delivery}
      end
    else
      {:ok, order}
    end
  end

  def record_handover(_repo, order, _steps, _by), do: {:ok, order}

  @doc """
  Trusted ingestion entry point, for a future provider adapter which actually
  supplies a verified occurred_at (not an ETA or webhook receipt time).
  event_id is the provider's stable delivery event identifier.
  """
  def record_provider_actual(order_id, source, event_id, %DateTime{} = occurred_at)
      when source in @provider_sources and is_binary(event_id) and byte_size(event_id) > 0 do
    occurred_at = DateTime.truncate(occurred_at, :second)

    with :ok <- utc?(occurred_at),
         :ok <- plausible_actual?(occurred_at) do
      Repo.transaction(fn ->
        order = lock_order!(order_id)

        unless match?(%Order{}, order),
          do: Repo.rollback(:not_found)

        unless order.fulfillment_type == :delivery and order.status == :completed and
                 DateTime.compare(occurred_at, order.inserted_at) != :lt and
                 DeliveryEvidence.provider_actual?(Repo, order.id),
               do: Repo.rollback(:not_eligible)

        source_name = Atom.to_string(source)
        existing = Repo.get_by(ActualEvent, source: source_name, event_id: event_id)

        if existing do
          assert_event!(existing, order, occurred_at)
          order
        else
          now = DateTime.utc_now() |> DateTime.truncate(:second)

          {:ok, _} =
            Repo.insert(
              %ActualEvent{
                order_id: order.id,
                source: source_name,
                event_id: event_id,
                occurred_at: occurred_at,
                received_at: now
              },
              on_conflict: :nothing,
              conflict_target: [:source, :event_id]
            )

          event = Repo.get_by!(ActualEvent, source: source_name, event_id: event_id)

          assert_event!(event, order, occurred_at)

          {:ok, updated} = DeliveryFacts.actual(Repo, order, occurred_at, now, source_name)
          updated
        end
      end)
      |> unwrap()
    end
  end

  def record_provider_actual(_, _, _, _), do: {:error, :invalid_event}

  def history(order_id),
    do:
      Repo.all(
        from(h in PromiseHistory,
          where: h.order_id == ^order_id,
          order_by: [asc: h.recorded_at, asc: h.id]
        )
      )

  defp lock_order!(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        Repo.one(
          from(o in Order, where: o.id == ^uuid and is_nil(o.deleted_at), lock: "FOR UPDATE")
        )

      :error ->
        nil
    end
  end

  defp assert_branch!(%Order{branch_id: branch_id}, branch_id), do: :ok
  defp assert_branch!(_, _), do: Repo.rollback(:not_found)

  defp assert_event!(event, order, occurred_at) do
    if event.order_id != order.id or DateTime.compare(event.occurred_at, occurred_at) != :eq,
      do: Repo.rollback(:event_conflict)
  end

  defp utc?(%DateTime{time_zone: "Etc/UTC"}), do: :ok
  defp utc?(_), do: {:error, :invalid_timestamp}

  defp plausible_actual?(at) do
    if DateTime.compare(at, DateTime.add(DateTime.utc_now(), 60, :second)) == :gt,
      do: {:error, :future_event},
      else: :ok
  end

  defp unwrap({:ok, value}), do: {:ok, value}
  defp unwrap({:error, reason}), do: {:error, reason}
end
