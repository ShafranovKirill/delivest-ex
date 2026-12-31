defmodule Delivest.Couriers do
  import Ecto.Query

  require Logger

  alias Delivest.{Audit, Features, Identity, Push, Repo}
  alias Delivest.Couriers.{Assignment, Cash, Contact, Delivery, Handover, Policy, Registry}
  alias Delivest.Identity.{Branch, Staff, StaffBranch}
  alias Delivest.Identity.Branch.{BranchInfo, CourierSettings}
  alias Delivest.Gateway
  alias Delivest.Integrations.YandexDelivery
  alias Delivest.Integrations.YandexDelivery.{ClaimLookupWorker, ClaimRequestWorker}
  alias Delivest.Oms
  alias Delivest.Oms.{Order, Orders}
  alias Delivest.Oms.Orders.Notifier
  alias Delivest.Payments.Payment

  @permission "orders.deliver"
  @rank %{preparing: 1, ready: 2}
  @handed_over [:picked_up, :delivered]
  @lost_limit 3
  @reporting {__MODULE__, :reporting}

  def permission, do: @permission

  defdelegate balance(branch_id, courier_id), to: Cash
  defdelegate balances(branch_id, courier_ids), to: Cash
  defdelegate empty_balance, to: Cash, as: :empty

  def settle(%Staff{} = staff, branch_id, courier_id, expected_balance \\ nil) do
    with {:ok, _settlement} = result <-
           Cash.settle(staff, branch_id, courier_id, expected_balance),
         do: broadcast(result, branch_id)
  end

  def subscribe(branch_id), do: Phoenix.PubSub.subscribe(Delivest.PubSub, topic(branch_id))

  def account?(%Staff{} = staff),
    do: Identity.can?(staff, @permission) and not Identity.can?(staff, "orders.update")

  def account?(_staff), do: false

  def providers, do: Enum.map(Registry.modules(), &{&1.key(), &1.name()})

  def settings(branch_id) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, branch} -> branch_settings(branch)
      _error -> nil
    end
  end

  def automatic?(branch_id) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, branch} -> not Gateway.active?(branch)
      _error -> false
    end
  end

  def own_enabled?(branch_id), do: Features.enabled?("couriers", {:branch, branch_id})

  def active_for_staff?(%Staff{id: courier_id}, branch_id) do
    Repo.exists?(
      where(
        Delivery,
        [d],
        d.branch_id == ^branch_id and d.provider == :staff and d.courier_id == ^courier_id and
          d.status in [:assigned, :picked_up]
      )
    )
  end

  def active_any_in_branch?(branch_id) do
    Repo.exists?(
      where(
        Delivery,
        [d],
        d.branch_id == ^branch_id and d.provider == :staff and
          d.status in [:assigned, :picked_up]
      )
    )
  end

  def unsettled_any_in_branch?(branch_id) do
    Repo.exists?(
      where(
        Payment,
        [p],
        p.branch_id == ^branch_id and p.status == :paid and
          p.method in [:cash, :card] and not is_nil(p.collected_by_id) and
          is_nil(p.settlement_id)
      )
    )
  end

  def unsettled_for_staff?(%Staff{id: courier_id}, branch_id) do
    Repo.exists?(
      where(
        Payment,
        [p],
        p.branch_id == ^branch_id and p.collected_by_id == ^courier_id and
          p.status == :paid and p.method in [:cash, :card] and is_nil(p.settlement_id)
      )
    )
  end

  defdelegate eligible?(order), to: Policy
  defdelegate assignable?(order), to: Policy

  def current(%Order{deliveries: deliveries}) when is_list(deliveries),
    do: deliveries |> Enum.filter(&Delivery.active?/1) |> List.last()

  def current(%Order{id: order_id}), do: active(order_id)

  def contact(%Order{deliveries: deliveries} = order) when is_list(deliveries),
    do: order |> current() |> Contact.build()

  def contact(_order), do: nil

  def handed_over?(%Order{deliveries: deliveries}) when is_list(deliveries),
    do: Enum.any?(deliveries, &(&1.status in @handed_over))

  def handed_over?(%Order{id: order_id}),
    do: Repo.exists?(where(Delivery, [d], d.order_id == ^order_id and d.status in ^@handed_over))

  def active(order_id) do
    Delivery
    |> where([d], d.order_id == ^order_id and d.status in ^Delivery.active())
    |> preload(:courier)
    |> Repo.one()
  end

  def list_couriers(branch_id) do
    Staff
    |> join(:inner, [s], sb in StaffBranch,
      on: sb.staff_id == s.id and sb.branch_id == ^branch_id
    )
    |> join(:inner, [s], r in assoc(s, :role))
    |> where([s], is_nil(s.deleted_at))
    |> where([_s, _sb, r], fragment("? @> ?::jsonb", r.permissions, ^[@permission]))
    |> order_by([s], asc: s.name, asc: s.login)
    |> Repo.all()
  end

  def list_open(branch_id) do
    if own_enabled?(branch_id) do
      branch_id
      |> deliveries()
      |> where([d], d.status == :searching and d.provider == :staff)
      |> Repo.all()
    else
      []
    end
  end

  def list_mine(%Staff{id: courier_id}, branch_id) do
    branch_id
    |> deliveries()
    |> where([d], d.courier_id == ^courier_id and d.status in [:assigned, :picked_up])
    |> Repo.all()
  end

  def list_carrying(branch_id) do
    branch_id
    |> deliveries()
    |> where([d], d.provider == :staff and d.status in [:assigned, :picked_up])
    |> Repo.all()
    |> Enum.group_by(& &1.courier_id)
  end

  def order_moved(%Order{} = order, event_id \\ nil) do
    result =
      case order.status do
        :cancelled -> close_active(order.id, :cancelled, :order_cancelled)
        :completed -> complete_active(order.id)
        :delivering -> pick_up_active(order.id)
        :ready -> [auto_start(order, event_id), notify_ready(order.id)]
        status when is_map_key(@rank, status) -> auto_start(order, event_id)
        _status -> :ok
      end

    case {order.status, result} do
      {status, {:error, _reason} = error} when status in [:cancelled, :completed, :delivering] ->
        error

      _other ->
        {:ok, order}
    end
  end

  def find(%Staff{} = staff, %Order{} = order) do
    with :ok <- Identity.authorize(staff, "orders.update", order.branch_id),
         true <- assignable?(order) || {:error, :not_available},
         %CourierSettings{source: source} <-
           settings(order.branch_id) || {:error, :not_available},
         nil <- active(order.id) do
      order |> start(source) |> audited(staff, "order.courier_search_started", order)
    else
      %Delivery{} -> {:error, :already_searching}
      error -> error
    end
  end

  def estimate(%Staff{} = staff, %Order{} = order) do
    with :ok <- Identity.authorize(staff, "orders.update", order.branch_id),
         true <- assignable?(order) || {:error, :not_available},
         %CourierSettings{source: :yandex} <-
           settings(order.branch_id) || {:error, :not_available} do
      order |> Repo.preload([:items]) |> Delivest.Integrations.YandexDelivery.estimate()
    else
      %CourierSettings{} -> {:error, :not_available}
      error -> error
    end
  end

  def assign(%Staff{} = staff, %Order{} = order, courier_id) do
    with :ok <- Identity.authorize(staff, "orders.update", order.branch_id),
         true <- assignable?(order) || {:error, :not_available},
         %Staff{} = courier <- branch_courier(order.branch_id, courier_id),
         {:ok, generation} <- own_generation(order.branch_id) do
      order
      |> locked(
        fn delivery, current_order ->
          if assignable?(current_order),
            do: reassign(delivery, current_order, courier, staff),
            else: {:error, :not_available}
        end,
        generation
      )
      |> audited(staff, "order.courier_assigned", order, %{courier: courier.name || courier.login})
      |> notified(:delivery_assigned)
    end
  end

  def unassign(%Staff{} = staff, %Order{} = order) do
    with :ok <- Identity.authorize(staff, "orders.update", order.branch_id) do
      action = fn restart?, generation ->
        order
        |> locked(
          fn
            %Delivery{status: :assigned, provider: :staff} = delivery, _order ->
              if restart?,
                do: restart(delivery, :unassigned),
                else: close(delivery, :failed, :unassigned)

            %Delivery{status: :assigned} = delivery, _order ->
              restart(delivery, :unassigned)

            _delivery, _order ->
              {:error, :not_assigned}
          end,
          generation
        )
        |> requested()
        |> audited(staff, "order.courier_unassigned", order)
      end

      case own_generation(order.branch_id) do
        {:ok, generation} ->
          case action.(true, generation) do
            {:error, :disabled} -> action.(false, nil)
            result -> result
          end

        {:error, :disabled} ->
          action.(false, nil)
      end
    end
  end

  def take(%Staff{} = courier, branch_id, delivery_id) do
    with :ok <- Identity.authorize(courier, @permission, branch_id),
         {:ok, generation} <- own_generation(branch_id) do
      courier |> Assignment.take(branch_id, delivery_id, generation) |> broadcast(branch_id)
    end
  end

  def refuse(%Staff{} = courier, branch_id, delivery_id) do
    with :ok <- Identity.authorize(courier, @permission, branch_id) do
      action = fn restart?, generation ->
        transact(
          branch_id,
          delivery_id,
          fn delivery ->
            if Policy.mine?(delivery, courier, :assigned) do
              if restart?,
                do: restart(delivery, :refused),
                else: close(delivery, :failed, :refused)
            else
              {:error, :not_yours}
            end
          end,
          generation
        )
        |> requested()
      end

      case own_generation(branch_id) do
        {:ok, generation} ->
          case action.(true, generation) do
            {:error, :disabled} -> action.(false, nil)
            result -> result
          end

        {:error, :disabled} ->
          action.(false, nil)
      end
    end
  end

  def pick_up(%Staff{} = courier, branch_id, delivery_id),
    do: move(courier, branch_id, delivery_id, :assigned, :delivering)

  def hand_over(%Staff{} = courier, branch_id, delivery_id),
    do: move(courier, branch_id, delivery_id, :picked_up, :completed)

  def report(%Delivery{id: id, order_id: order_id}, state, details) do
    previous = Repo.get(Delivery, id)
    outer_transaction? = Repo.in_transaction?()

    result = report_transaction(order_id, id, state, details)

    case result do
      {:ok, delivery} = success ->
        if not outer_transaction? && previous &&
             (previous.status != delivery.status ||
                Map.delete(previous.details || %{}, "synced_at") !=
                  Map.delete(delivery.details || %{}, "synced_at")),
           do: broadcast(success, delivery.branch_id)

        success

      error ->
        error
    end
  end

  def publish_report(%Delivery{} = delivery),
    do: broadcast({:ok, delivery}, delivery.branch_id)

  defp report_transaction(order_id, id, state, details) do
    Process.put(@reporting, true)

    order_transaction(fn ->
      if order_id, do: Repo.one(from o in Order, where: o.id == ^order_id, lock: "FOR UPDATE")
      delivery = Repo.one(from d in Delivery, where: d.id == ^id, lock: "FOR UPDATE")
      report_locked(delivery, state, details) |> unwrap()
    end)
  after
    Process.delete(@reporting)
  end

  defp order_transaction(fun),
    do: Notifier.with_commit_notifications(fn -> Repo.transaction(fun) end)

  defp report_locked(delivery, state, details) do
    case delivery do
      %Delivery{} = delivery ->
        if Delivery.active?(delivery) do
          action = fn ->
            if stale_provider_state?(delivery, state, details) do
              {:ok, delivery}
            else
              delivery |> put_details(details) |> reported_safely(state)
            end
          end

          if delivery.provider == :staff and state == :lost do
            case with_own_couriers(delivery.branch_id, action) do
              {:error, :disabled} -> close(delivery, :failed, :not_found)
              result -> result |> changed() |> requested()
            end
          else
            action.()
          end
        else
          {:ok, delivery}
        end

      nil ->
        {:error, :not_found}
    end
  end

  defp reported_safely(
         %Delivery{provider: :yandex, details: %{"status" => "cancelled_with_items_on_hands"}} =
           delivery,
         :cancelled
       ),
       do: {:ok, delivery}

  defp reported_safely(%Delivery{details: %{"manual_delivered" => true}} = delivery, state) do
    if state == :delivered,
      do: finish(delivery, :delivered, nil),
      else:
        if(state in [:failed, :cancelled, :lost, :returned_finished],
          do: finish(delivery, :failed, :provider_error),
          else: {:ok, delivery}
        )
  end

  defp reported_safely(%Delivery{status: :picked_up} = delivery, state)
       when state in [:lost, :failed, :cancelled, :returned_finished],
       do: finish(delivery, :failed, :provider_error)

  defp reported_safely(delivery, :returned_finished),
    do: finish(delivery, :failed, :provider_error)

  defp reported_safely(delivery, state), do: reported(delivery, state)

  defp stale_provider_state?(%Delivery{provider: key, details: known}, state, incoming) do
    with {:ok, provider} <- Registry.fetch(key),
         true <- function_exported?(provider, :stale_report?, 3) do
      provider.stale_report?(known, state, incoming)
    else
      _ -> false
    end
  end

  defp put_details(delivery, details) do
    merged = Map.merge(delivery.details, details)
    delivery |> Delivery.provider_changeset(%{details: merged}) |> Repo.update!()
  end

  defp reported(%Delivery{status: :searching} = delivery, state)
       when state in [:assigned, :picked_up, :delivered] do
    delivery
    |> Delivery.provider_assign_changeset()
    |> Repo.update!()
    |> reported(state)
  end

  defp reported(%Delivery{status: :assigned} = delivery, state)
       when state in [:picked_up, :delivered] do
    with {:ok, _order} <- advance(delivery, :delivering) do
      delivery
      |> Repo.reload!()
      |> then(fn
        %Delivery{status: :assigned} = left ->
          left |> Delivery.pick_up_changeset() |> Repo.update!()

        moved ->
          moved
      end)
      |> reported(state)
    end
  end

  defp reported(%Delivery{status: :picked_up} = delivery, :delivered) do
    with {:ok, %Order{status: :completed}} <- advance(delivery, :completed) do
      delivery |> Repo.reload!() |> Delivery.close_changeset(:delivered, nil) |> Repo.update()
    else
      {:ok, _order} -> {:ok, Repo.reload!(delivery)}
      error -> error
    end
  end

  defp reported(%Delivery{} = delivery, :lost) do
    if lost_count(delivery.order_id) + 1 < @lost_limit,
      do: restart(delivery, :not_found),
      else: close(delivery, :failed, :not_found)
  end

  defp reported(%Delivery{} = delivery, :failed), do: close(delivery, :failed, :provider_error)

  defp reported(%Delivery{} = delivery, :cancelled),
    do: close(delivery, :cancelled, :provider_cancelled)

  defp reported(%Delivery{} = delivery, _state), do: {:ok, delivery}

  defp advance(%Delivery{order_id: order_id}, to) do
    case Repo.get(Order, order_id) do
      nil -> {:error, :order_not_found}
      order -> Oms.advance_order(order, to, :delivery)
    end
  end

  defp lost_count(order_id) do
    Delivery
    |> where([d], d.order_id == ^order_id and d.close_reason == :not_found)
    |> select([d], count(d.id))
    |> Repo.one()
  end

  defp move(courier, branch_id, delivery_id, from, to) do
    with :ok <- Identity.authorize(courier, @permission, branch_id),
         {:ok, delivery} <- fetch(branch_id, delivery_id),
         {:ok, {order, updated}} <- Handover.move(delivery, courier, from, to) do
      broadcast({:ok, updated}, branch_id)
      order_moved(order)
    end
  end

  defp reassign(%Delivery{status: :picked_up}, _order, _courier, _staff),
    do: {:error, :picked_up}

  defp reassign(%Delivery{provider: :yandex, external_id: nil}, _order, _courier, _staff),
    do: {:error, :already_searching}

  defp reassign(
         %Delivery{status: :assigned, courier_id: id} = delivery,
         _order,
         %{id: id},
         _staff
       ),
       do: {:ok, delivery}

  defp reassign(
         %Delivery{status: :searching, provider: :staff} = delivery,
         _order,
         courier,
         staff
       ),
       do: delivery |> Delivery.assign_changeset(courier, staff) |> Repo.update()

  defp reassign(%Delivery{} = delivery, order, courier, staff) do
    with {:ok, _closed} <- close(delivery, :failed, :reassigned),
         do: reassign(nil, order, courier, staff)
  end

  defp reassign(nil, order, courier, staff) do
    if unresolved_yandex?(order.id) do
      {:error, :already_searching}
    else
      order.id
      |> Delivery.new(order.branch_id, :staff)
      |> Delivery.assign_changeset(courier, staff)
      |> Repo.insert()
    end
  end

  defp restart(%Delivery{provider: :staff} = delivery, reason) do
    with {:ok, _closed} <- close(delivery, :failed, reason) do
      delivery.order_id
      |> Delivery.new(delivery.branch_id, delivery.provider)
      |> Repo.insert()
    end
  end

  defp restart(%Delivery{} = delivery, reason) do
    with {:ok, _closed} <- close(delivery, :failed, reason),
         %Order{} = order <- Repo.get(Order, delivery.order_id) || {:error, :order_not_found} do
      if assignable?(order), do: start(order, delivery.provider), else: {:ok, delivery}
    end
  end

  defp auto_start(%Order{} = order, event_id) do
    with true <- eligible?(order),
         true <- automatic?(order.branch_id),
         %CourierSettings{search: search, source: source} when search != :manual <-
           settings(order.branch_id),
         true <- @rank[order.status] >= @rank[search],
         false <- started?(order.id) do
      start(order, source, event_id)
    end
  end

  defp start(%Order{} = order, key, event_id \\ nil) do
    if unresolved_yandex?(order.id),
      do: {:error, :already_searching},
      else: start_delivery(order, key, event_id)
  end

  defp start_delivery(%Order{} = order, :staff, event_id) do
    outer_transaction? = Repo.in_transaction?()
    event_transaction? = is_binary(event_id) and outer_transaction?

    work = fn ->
      current =
        Repo.one(
          from o in Order,
            where: o.id == ^order.id and o.branch_id == ^order.branch_id,
            lock: "FOR UPDATE"
        )

      cond do
        not assignable?(current) ->
          {:error, :not_available}

        active(order.id) ->
          {:error, :already_searching}

        true ->
          with_own_couriers(order.branch_id, fn ->
            changeset = Delivery.new(order.id, order.branch_id, :staff)

            changeset =
              if is_binary(event_id),
                do: Ecto.Changeset.put_change(changeset, :id, event_id),
                else: changeset

            case Repo.insert(changeset) do
              {:error, %Ecto.Changeset{}} -> {:error, :already_searching}
              result -> result
            end
          end)
      end
    end

    if outer_transaction? do
      work.()
    else
      case order_transaction(work) do
        {:ok, result} -> result
        error -> error
      end
    end
    |> then(fn result ->
      if event_transaction?, do: result, else: result |> changed() |> requested()
    end)
  end

  defp start_delivery(%Order{} = order, :yandex, event_id) do
    deferred? = Repo.in_transaction?()

    changeset =
      Delivery.new(order.id, order.branch_id, :yandex)
      |> Ecto.Changeset.put_change(:details, %{"lookup" => true, "create_pending" => true})

    changeset =
      if is_binary(event_id),
        do: Ecto.Changeset.put_change(changeset, :id, event_id),
        else: changeset

    with {:ok, provider} <- Registry.fetch(:yandex),
         {:ok, delivery} <- reserve_external_search(order, changeset, deferred?) do
      if deferred? do
        {:ok, delivery}
      else
        send_external_search(provider, delivery, order)
      end
    else
      {:error, %Ecto.Changeset{}} -> {:error, :already_searching}
      error -> error
    end
  end

  defp reserve_external_search(order, changeset, deferred?) do
    order_transaction(fn ->
      current = Repo.one!(from o in Order, where: o.id == ^order.id, lock: "FOR UPDATE")

      cond do
        not assignable?(current) ->
          Repo.rollback(:not_available)

        unresolved_yandex?(order.id) ->
          Repo.rollback(:already_searching)

        true ->
          # A job reserved from an order event must commit together with the
          # delivery row before the provider ever sees its request ID.
          delivery = Repo.insert(changeset) |> unwrap()
          if deferred?, do: ClaimRequestWorker.enqueue(delivery.id) |> unwrap()
          delivery
      end
    end)
  end

  def request_yandex_search(id) do
    with %Delivery{provider: :yandex, external_id: nil} = delivery <- Repo.get(Delivery, id),
         %Order{} = order <- Repo.get(Order, delivery.order_id) do
      cond do
        delivery.details["lookup_token"] ->
          ClaimLookupWorker.enqueue(delivery, order)

        delivery.details["create_pending"] != true ->
          :ok

        not Delivery.active?(delivery) or not assignable?(order) ->
          close_missing_yandex_claim(delivery, :rejected)

        true ->
          case Registry.fetch(:yandex) do
            {:ok, provider} -> send_external_search(provider, delivery, order)
            error -> error
          end
      end
    else
      _missing_or_settled -> :ok
    end
  end

  defp send_external_search(provider, delivery, order) do
    case provider.start(delivery, order) do
      {:ok, attrs} ->
        result = delivery |> persist_external_search(attrs) |> changed()

        with {:ok, %Delivery{external_id: id} = updated} when is_binary(id) <- result,
             true <- Delivery.active?(updated),
             %Order{status: :ready} <- Repo.get(Order, order.id) do
          notify_ready(order.id)
        end

        result

      {:error, reason} ->
        Logger.warning("order #{order.number}: Yandex courier search failed (#{inspect(reason)})")
        close_missing_yandex_claim(delivery, :rejected)
        {:error, reason}
    end
  end

  defp persist_external_search(delivery, attrs) do
    order_transaction(fn ->
      order = Repo.one!(from o in Order, where: o.id == ^delivery.order_id, lock: "FOR UPDATE")
      current = Repo.one!(from d in Delivery, where: d.id == ^delivery.id, lock: "FOR UPDATE")

      attrs =
        if attrs[:external_id] && not Delivery.active?(current) do
          # A concurrent cancellation had no claim ID to send to the provider.
          # Keep the late response for manual verification and block replacement.
          Map.put(attrs, :details, Map.merge(current.details, %{"lookup_review" => true}))
        else
          attrs
        end

      updated = current |> Delivery.provider_changeset(attrs) |> Repo.update() |> unwrap()
      YandexDelivery.settle_claim_payment(order, updated)
      updated
    end)
  end

  defp with_own_couriers(branch_id, fun) do
    scope = {:branch, branch_id}

    with {:ok, generation} <- Features.snapshot("couriers", scope),
         {:ok, result} <- publish_own_courier_work(scope, generation, fun) do
      result
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp publish_own_courier_work(scope, generation, fun) do
    if Repo.in_transaction?() do
      Features.publish_if_enabled([{"couriers", scope, generation}], fun)
    else
      Features.with_enabled("couriers", scope, generation, fun)
    end
  end

  def publish_started_staff_delivery(event_id) do
    case Repo.get(Delivery, event_id) do
      %Delivery{provider: :staff, status: :searching} = delivery ->
        {:ok, delivery} |> changed() |> requested()
        :ok

      _ ->
        :ok
    end
  end

  defp own_generation(branch_id), do: Features.snapshot("couriers", {:branch, branch_id})

  def give_up(%Delivery{} = delivery) do
    if Delivery.active?(delivery) and delivery.details["lookup"] != true,
      do: report(delivery, :failed, %{}),
      else: {:ok, delivery}
  end

  def close_missing_yandex_claim(%Delivery{} = delivery, evidence) do
    result =
      order_transaction(fn ->
        Repo.one(from o in Order, where: o.id == ^delivery.order_id, lock: "FOR UPDATE")

        case Repo.one(from d in Delivery, where: d.id == ^delivery.id, lock: "FOR UPDATE") do
          %Delivery{provider: :yandex, external_id: nil} = current ->
            clear_missing_yandex_claim(current, evidence)

          _resolved ->
            nil
        end
      end)

    changed(result)
  end

  defp clear_missing_yandex_claim(delivery, evidence) do
    if evidence == :rejected or delivery.details["lookup_multiple"] != true do
      details =
        Map.drop(delivery.details, ["create_pending", "lookup", "lookup_review", "lookup_token"])

      changeset =
        if Delivery.active?(delivery) do
          delivery
          |> Delivery.close_changeset(:failed, :provider_error)
          |> Ecto.Changeset.put_change(:details, details)
        else
          Delivery.provider_changeset(delivery, %{details: details})
        end

      changeset |> Repo.update() |> unwrap()
    end
  end

  defp notify_ready(order_id) do
    with %Delivery{provider: key, external_id: external_id} = delivery
         when not is_nil(external_id) <- active(order_id),
         {:ok, provider} <- Registry.fetch(key),
         true <- function_exported?(provider, :order_ready, 1),
         {:error, reason} <- provider.order_ready(delivery) do
      Logger.warning("delivery #{delivery.id}: #{key} order ready failed (#{inspect(reason)})")
    end

    :ok
  end

  defp close_active(order_id, status, reason) do
    case active(order_id) do
      nil -> :ok
      delivery -> close(delivery, status, reason)
    end
  end

  defp complete_active(order_id) do
    case active(order_id) do
      nil -> :ok
      %Delivery{provider: :yandex, details: %{"manual_delivered" => true}} -> :ok
      %Delivery{status: :searching} = delivery -> close(delivery, :cancelled, :order_completed)
      delivery -> close(delivery, :delivered, nil)
    end
  end

  defp pick_up_active(order_id) do
    case active(order_id) do
      %Delivery{status: :assigned} = delivery ->
        delivery |> Delivery.pick_up_changeset() |> Repo.update() |> changed()

      %Delivery{status: :searching} = delivery ->
        close(delivery, :cancelled, :handed_over)

      _delivery ->
        :ok
    end
  end

  defp close(%Delivery{} = delivery, status, reason) do
    case if(status != :delivered, do: cancel_at_provider(delivery), else: :ok) do
      :ok ->
        finish(delivery, status, reason)

      {:error, {:paid_cancel, price}} when reason == :order_cancelled ->
        hold_cancel(delivery, price)

      {:error, _reason} = error ->
        error
    end
  end

  defp finish(delivery, status, reason) do
    delivery
    |> Delivery.close_changeset(status, reason)
    |> Repo.update()
    |> changed()
  end

  defp hold_cancel(%Delivery{details: details} = delivery, price) do
    delivery
    |> Ecto.Changeset.change(details: Map.put(details || %{}, "cancel_price", price))
    |> Repo.update()
    |> changed()
  end

  defp cancel_at_provider(%Delivery{provider: key} = delivery) do
    with {:ok, provider} <- Registry.fetch(key) do
      case provider.cancel(delivery) do
        {:error, {:paid_cancel, _price}} = error ->
          error

        {:error, reason} = error ->
          Logger.warning("delivery #{delivery.id}: #{key} cancel failed (#{inspect(reason)})")
          error

        :ok ->
          :ok
      end
    end
  end

  def cancel_pending(%Order{deliveries: deliveries}) when is_list(deliveries) do
    case Enum.find(deliveries, &(Delivery.active?(&1) and &1.details["cancel_price"])) do
      %Delivery{details: %{"cancel_price" => price}} -> price
      nil -> nil
    end
  end

  def cancel_pending(_order), do: nil

  def confirm_cancel(%Staff{} = staff, %Order{} = order) do
    with :ok <- Identity.authorize(staff, "orders.update", order.branch_id),
         %Delivery{details: %{"cancel_price" => _}, provider: :yandex} = delivery <-
           active(order.id) || {:error, :not_available} do
      case YandexDelivery.confirm_paid_cancel(delivery) do
        :ok ->
          delivery
          |> finish(:cancelled, :order_cancelled)
          |> audited(staff, "order.courier_paid_cancel_confirmed", order)

        {:error, {:paid_cancel, price}} = error ->
          hold_cancel(delivery, price)
          error

        error ->
          error
      end
    else
      %Delivery{} -> {:error, :not_available}
      error -> error
    end
  end

  defp started?(order_id), do: Repo.exists?(where(Delivery, [d], d.order_id == ^order_id))

  defp unresolved_yandex?(order_id) do
    Repo.exists?(
      from d in Delivery,
        where:
          d.order_id == ^order_id and d.provider == :yandex and
            fragment("?->>'lookup' = 'true'", d.details)
    )
  end

  defp branch_courier(branch_id, courier_id) do
    Enum.find(list_couriers(branch_id), &(&1.id == courier_id)) || {:error, :not_a_courier}
  end

  defp deliveries(branch_id) do
    Delivery
    |> join(:inner, [d], o in assoc(d, :order))
    |> where([d, o], d.branch_id == ^branch_id and is_nil(o.deleted_at))
    |> order_by([d], asc: d.inserted_at)
    |> preload([_d, o], order: {o, [:client, items: :modifiers]})
  end

  defp fetch(branch_id, delivery_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(delivery_id),
         %Delivery{} = delivery <- Repo.get_by(Delivery, id: uuid, branch_id: branch_id) do
      {:ok, delivery}
    else
      _ -> {:error, :not_found}
    end
  end

  defp transact(branch_id, delivery_id, fun, generation) do
    with {:ok, uuid} <- Ecto.UUID.cast(delivery_id) do
      Repo.transaction(fn ->
        with_gate(branch_id, generation, fn ->
          Delivery
          |> where([d], d.id == ^uuid and d.branch_id == ^branch_id)
          |> lock("FOR UPDATE")
          |> Repo.one()
          |> case do
            nil -> Repo.rollback(:not_found)
            delivery -> unwrap(fun.(delivery))
          end
        end)
      end)
      |> broadcast(branch_id)
    else
      :error -> {:error, :not_found}
    end
  end

  defp locked(%Order{} = order, fun, generation) do
    Repo.transaction(fn ->
      current_order =
        Repo.one(
          from o in Order,
            where: o.id == ^order.id and o.branch_id == ^order.branch_id,
            lock: "FOR UPDATE"
        ) ||
          Repo.rollback(:not_available)

      with_gate(order.branch_id, generation, fn ->
        Delivery
        |> where([d], d.order_id == ^order.id and d.status in ^Delivery.active())
        |> lock("FOR UPDATE")
        |> Repo.one()
        |> then(&fun.(&1, current_order))
        |> unwrap()
      end)
    end)
    |> broadcast(order.branch_id)
  end

  defp with_gate(_branch_id, nil, fun), do: fun.()

  defp with_gate(branch_id, generation, fun) do
    Features.publish_if_enabled([{"couriers", {:branch, branch_id}, generation}], fun)
    |> unwrap()
  end

  defp audited(result, staff, action, order, metadata \\ %{})

  defp audited({:ok, _delivery} = result, staff, action, order, metadata) do
    Audit.record(staff, action, order, metadata: metadata)
    result
  end

  defp audited(error, _staff, _action, _order, _metadata), do: error

  defp requested({:ok, %Delivery{provider: :staff, status: :searching}} = result),
    do: notified(result, :delivery_requested)

  defp requested(result), do: result

  defp notified({:ok, %Delivery{id: id}} = result, event) do
    Push.notify_staff(event, id)
    result
  end

  defp notified(result, _event), do: result

  defp unwrap({:ok, value}), do: value
  defp unwrap({:error, reason}), do: Repo.rollback(reason)

  defp changed({:ok, %Delivery{branch_id: branch_id}} = result), do: broadcast(result, branch_id)
  defp changed(error), do: error

  defp broadcast({:ok, value} = result, branch_id) do
    unless Process.get(@reporting) do
      Phoenix.PubSub.broadcast(
        Delivest.PubSub,
        topic(branch_id),
        {:deliveries_changed, branch_id}
      )

      with %Delivery{order_id: order_id} <- value, do: Orders.courier_changed(order_id)
    end

    result
  end

  defp broadcast(error, _branch_id), do: error

  defp branch_settings(%Branch{info: %BranchInfo{couriers: %CourierSettings{} = settings}}),
    do: settings

  defp branch_settings(_branch), do: %CourierSettings{}

  defp topic(branch_id), do: "couriers:#{branch_id}"
end

defmodule Delivest.Couriers.Policy do
  alias Delivest.Couriers.Delivery
  alias Delivest.Identity.Staff
  alias Delivest.Oms.{Order, OrderFlow}

  @before_pickup [:accepted, :preparing, :ready]

  def eligible?(%Order{fulfillment_type: :delivery, crm: nil} = order),
    do: OrderFlow.active?(order)

  def eligible?(_order), do: false

  def assignable?(%Order{status: status} = order),
    do: status in @before_pickup and eligible?(order)

  def assignable?(_order), do: false

  def mine?(%Delivery{provider: :staff, courier_id: id, status: status}, %Staff{id: id}, status),
    do: true

  def mine?(_delivery, _courier, _status), do: false
end

defmodule Delivest.Couriers.Assignment do
  import Ecto.Query

  alias Delivest.{Features, Repo}
  alias Delivest.Couriers.{Delivery, Policy}
  alias Delivest.Identity.Staff
  alias Delivest.Oms.Order

  def take(%Staff{} = courier, branch_id, delivery_id, generation) do
    with {:ok, uuid} <- Ecto.UUID.cast(delivery_id),
         %Delivery{} = delivery <- Repo.get_by(Delivery, id: uuid, branch_id: branch_id) do
      Repo.transaction(fn ->
        order =
          Repo.one(
            from o in Order,
              where: o.id == ^delivery.order_id and o.branch_id == ^branch_id,
              lock: "FOR UPDATE"
          )

        if is_nil(order), do: Repo.rollback(:not_available)

        Features.publish_if_enabled(
          [{"couriers", {:branch, branch_id}, generation}],
          fn ->
            current =
              Repo.one(
                from d in Delivery,
                  where: d.id == ^uuid and d.branch_id == ^branch_id and d.order_id == ^order.id,
                  lock: "FOR UPDATE"
              )

            cond do
              not Policy.assignable?(order) ->
                Repo.rollback(:not_available)

              not match?(%Delivery{status: :searching, provider: :staff}, current) ->
                Repo.rollback(:taken)

              true ->
                current |> Delivery.assign_changeset(courier, nil) |> Repo.update!()
            end
          end
        )
        |> case do
          {:ok, result} -> result
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    else
      _ -> {:error, :not_found}
    end
  end
end

defmodule Delivest.Couriers.Handover do
  import Ecto.Query

  alias Delivest.{Oms, Repo}
  alias Delivest.Couriers.{Delivery, Policy}
  alias Delivest.Identity.Staff
  alias Delivest.Oms.Order
  alias Delivest.Oms.Orders.Notifier

  def move(%Delivery{} = delivery, %Staff{} = courier, from, to)
      when to in [:delivering, :completed] do
    Notifier.with_commit_notifications(fn ->
      Repo.transaction(fn ->
        order =
          Repo.one(
            from o in Order,
              where: o.id == ^delivery.order_id and o.branch_id == ^delivery.branch_id,
              lock: "FOR UPDATE"
          ) || Repo.rollback(:order_not_found)

        current =
          Repo.one(
            from d in Delivery,
              where:
                d.id == ^delivery.id and d.order_id == ^order.id and
                  d.branch_id == ^order.branch_id,
              lock: "FOR UPDATE"
          )

        if not Policy.mine?(current, courier, from), do: Repo.rollback(:not_yours)

        case Oms.advance_order(order, to, {:courier, courier}) do
          {:ok, order} ->
            updated =
              case to do
                :delivering -> Delivery.pick_up_changeset(current)
                :completed -> Delivery.close_changeset(current, :delivered, nil)
              end
              |> Repo.update!()

            {order, updated}

          {:error, :skipped_step} ->
            Repo.rollback(:not_ready)

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)
    end)
  end
end
