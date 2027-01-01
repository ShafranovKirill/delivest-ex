defmodule Delivest.Oms.Orders do
  import Ecto.Query, warn: false

  alias Delivest.Audit

  alias Delivest.Oms.{
    Order,
    OrderDeadline,
    OrderEvents,
    OrderFlow,
    OrderLock,
    OrderScopes,
    OrderTransition
  }

  alias Delivest.Oms.Orders.{DraftCart, Filter, Notifier, StatusChange, Update}
  alias Delivest.Checkout.Transaction
  alias Delivest.Repo
  alias Delivest.Identity.Branch.BranchInfo

  defdelegate subscribe(branch_id), to: Notifier
  defdelegate unsubscribe(branch_id), to: Notifier
  defdelegate subscribe_owner(kind, id), to: Notifier
  defdelegate subscribe_branch(branch_id), to: Notifier
  defdelegate create_order(attrs, opts \\ []), to: Transaction, as: :run
  defdelegate update_order(order, attrs, opts \\ []), to: Update, as: :run
  defdelegate create_draft_cart(order), to: DraftCart, as: :create
  defdelegate populate_cart_from_order(order, cart_id), to: DraftCart, as: :populate
  defdelegate advance_order(order, to, by, opts \\ []), to: StatusChange, as: :run
  defdelegate revert_order_status(order, staff, reason), to: StatusChange, as: :revert
  defdelegate acknowledge_cancel(order, staff), to: StatusChange
  defdelegate courier_changed(order_id), to: Notifier
  defdelegate sold_orders(query), to: OrderScopes, as: :sold
  defdelegate sold_filter(), to: OrderScopes, as: :sold
  defdelegate cancelled_filter(), to: OrderScopes, as: :cancelled
  defdelegate lost_filter(), to: OrderScopes, as: :lost

  def payment_confirmed(%Order{id: id}, change) when change in [:authorized, :paid] do
    order = Repo.get!(Order, id)
    Notifier.publish({:ok, order}, [:order, :created])

    if change == :authorized and Delivest.Payments.skip_confirmation_call?(order.branch_id) do
      advance_order(order, :accepted, :system)
    else
      :ok
    end
  end

  def open_after_payment(repo, %Order{awaiting_payment: true} = order) do
    with {:ok, order} <- order |> Ecto.Changeset.change(awaiting_payment: false) |> repo.update(),
         {:ok, _event} <- OrderEvents.created(repo, order, :system) do
      {:ok, order}
    end
  end

  def open_after_payment(_repo, order), do: {:ok, order}

  def record_payment_event(repo, order, payment, change, by) do
    OrderEvents.payment_changed(repo, order, payment, change, OrderEvents.actor(by, order))
  end

  def paginate_orders(params, page_params) do
    with {:ok, {orders, meta}} <-
           params
           |> filtered()
           |> sorted(Filter.normalize_params(params))
           |> Flop.validate_and_run(page_params, for: Order) do
      {:ok, {preload_staff_orders(orders), meta}}
    end
  end

  defp preload_staff_orders(orders) do
    Repo.preload(orders, [
      :client,
      :receipts,
      payments: :refunds,
      items: :modifiers,
      transitions: [:staff],
      deliveries: [:courier]
    ])
  end

  def list_latest_orders(params, limit) do
    params
    |> filtered()
    |> order_by([o], desc: o.inserted_at, desc: o.id)
    |> limit(^limit)
    |> preload([:client, items: :modifiers])
    |> Repo.all()
  end

  defp filtered(params) do
    Order
    |> where([o], is_nil(o.deleted_at))
    |> Filter.apply_filters(Filter.normalize_params(params))
  end

  def count_by_status(params) do
    params
    |> Map.drop([:status, "status"])
    |> filtered()
    |> exclude(:order_by)
    |> group_by([o], o.status)
    |> select([o], {o.status, count()})
    |> Repo.all()
    |> Map.new()
  end

  defp sorted(query, %{"sort" => "time"}), do: query

  defp sorted(query, %{"branch_id" => branch_id}) when is_binary(branch_id),
    do: OrderDeadline.by_urgency(query, OrderDeadline.delivery_minutes(branch_id))

  defp sorted(query, _params), do: query

  def count_client_orders(client_id) do
    Order
    |> where([o], o.client_id == ^client_id and is_nil(o.deleted_at))
    |> where(^OrderScopes.sold())
    |> Repo.aggregate(:count)
  end

  def count_unconfirmed(branch_id) do
    Order
    |> where([o], o.branch_id == ^branch_id and o.status == :created and is_nil(o.deleted_at))
    |> Repo.aggregate(:count)
  end

  def get_client_order(nil, _order_id), do: nil

  def get_client_order(client_id, order_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(order_id) do
      Order
      |> where([o], o.id == ^uuid and o.client_id == ^client_id and is_nil(o.deleted_at))
      |> preload(items: :modifiers)
      |> Repo.one()
    else
      :error -> nil
    end
  end

  def get_order_for_owner(nil, nil, _order_id), do: nil

  def get_order_for_owner(session_id, client_id, order_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(order_id) do
      Order
      |> where([o], o.id == ^uuid and is_nil(o.deleted_at))
      |> where(^owner_filter(session_id, client_id))
      |> preload(items: :modifiers)
      |> Repo.one()
    else
      :error -> nil
    end
  end

  def list_client_orders(client_id, branch_scope, limit \\ 50) do
    client_orders_query(client_id, branch_scope)
    |> order_by([o], desc: o.inserted_at, desc: o.id)
    |> limit(^limit)
    |> preload(items: :modifiers)
    |> Repo.all()
  end

  def paginate_client_orders(client_id, branch_scope, page, page_size)
      when is_integer(page) and page > 0 and page_size in [20, 50, 100] do
    query = client_orders_query(client_id, branch_scope)
    total = Repo.aggregate(query, :count)
    pages = max(1, div(total + page_size - 1, page_size))
    page = min(page, pages)

    orders =
      query
      |> order_by([o], desc: o.inserted_at, desc: o.id)
      |> limit(^page_size)
      |> offset(^((page - 1) * page_size))
      |> preload(:items)
      |> Repo.all()

    {orders, %{page: page, page_size: page_size, pages: pages, total: total}}
  end

  defp client_orders_query(client_id, branch_scope) do
    query = where(Order, [o], o.client_id == ^client_id and is_nil(o.deleted_at))

    case branch_scope do
      :all -> query
      ids -> where(query, [o], o.branch_id in ^ids)
    end
  end

  def list_guest_orders(branch_id, phone, extension, limit)
      when is_binary(phone) and phone != "" do
    Order
    |> where([o], o.branch_id == ^branch_id and is_nil(o.deleted_at))
    |> where([o], is_nil(o.client_id) or o.guest_session_access)
    |> where([o], o.customer_phone == ^phone)
    |> guest_extension(extension)
    |> order_by([o], desc: o.inserted_at, desc: o.id)
    |> limit(^limit)
    |> Repo.all()
  end

  defp guest_extension(query, extension) when extension in [nil, ""],
    do: where(query, [o], is_nil(o.customer_phone_ext) or o.customer_phone_ext == "")

  defp guest_extension(query, extension),
    do: where(query, [o], o.customer_phone_ext == ^extension)

  def list_client_orders_page(client_id, limit, cursor) do
    query =
      Order
      |> where([o], o.client_id == ^client_id and is_nil(o.deleted_at))
      |> order_by([o], desc: o.inserted_at, desc: o.id)
      |> limit(^(limit + 1))

    query =
      case cursor do
        nil ->
          query

        {at, id} ->
          where(query, [o], o.inserted_at < ^at or (o.inserted_at == ^at and o.id < ^id))
      end

    orders = query |> preload(items: :modifiers) |> Repo.all()
    page = Enum.take(orders, limit)

    next_cursor =
      if length(orders) > limit, do: encode_client_order_cursor(List.last(page)), else: nil

    %{orders: page, next_cursor: next_cursor}
  end

  defp encode_client_order_cursor(order) do
    Base.url_encode64(DateTime.to_iso8601(order.inserted_at) <> "|" <> order.id, padding: false)
  end

  def list_active_orders(session_id, client_id \\ nil)
  def list_active_orders(nil, nil), do: []

  def list_active_orders(session_id, client_id) do
    since = DateTime.add(DateTime.utc_now(), -active_hours(), :hour)

    Order
    |> where(^owner_filter(session_id, client_id))
    |> where([o], is_nil(o.deleted_at))
    |> where([o], o.inserted_at >= ^since and o.status not in ^OrderFlow.final())
    |> order_by([o], desc: o.inserted_at)
    |> preload(items: :modifiers, deliveries: :courier)
    |> Repo.all()
  end

  def list_active_orders_page(nil, nil, _limit, _cursor), do: %{orders: [], next_cursor: nil}

  def list_active_orders_page(session_id, client_id, limit, cursor)
      when is_integer(limit) and limit in 1..100 do
    query =
      Order
      |> where(^owner_filter(session_id, client_id))
      |> where([o], is_nil(o.deleted_at) and o.status not in ^OrderFlow.final())
      |> order_by([o], desc: o.inserted_at, desc: o.id)
      |> limit(^(limit + 1))

    query =
      case decode_client_order_cursor(cursor) do
        nil ->
          query

        {at, id} ->
          where(query, [o], o.inserted_at < ^at or (o.inserted_at == ^at and o.id < ^id))
      end

    orders = query |> preload(items: :modifiers, deliveries: :courier) |> Repo.all()
    page = Enum.take(orders, limit)

    next_cursor =
      if length(orders) > limit, do: encode_client_order_cursor(List.last(page)), else: nil

    %{orders: page, next_cursor: next_cursor}
  end

  def list_active_queue_page(branch_ids, limit, cursor, filters \\ %{})

  def list_active_queue_page(branch_ids, limit, cursor, filters)
      when is_list(branch_ids) and is_integer(limit) and limit in 1..100 do
    query =
      filters
      |> Map.put(:active, true)
      |> filtered()
      |> where([o], o.branch_id in ^branch_ids)
      |> where([o], o.status not in ^OrderFlow.final())
      |> order_by([o], desc: o.inserted_at, desc: o.id)
      |> limit(^(limit + 1))

    query =
      case decode_client_order_cursor(cursor) do
        nil ->
          query

        {at, id} ->
          where(query, [o], o.inserted_at < ^at or (o.inserted_at == ^at and o.id < ^id))
      end

    orders = Repo.all(query)
    page = orders |> Enum.take(limit) |> preload_staff_orders()

    next_cursor =
      if length(orders) > limit, do: encode_client_order_cursor(List.last(page)), else: nil

    %{orders: page, next_cursor: next_cursor}
  end

  defp decode_client_order_cursor(nil), do: nil

  defp decode_client_order_cursor(cursor) when is_binary(cursor) do
    with {:ok, decoded} <- Base.url_decode64(cursor, padding: false),
         [at, id] <- String.split(decoded, "|", parts: 2),
         {:ok, datetime, _} <- DateTime.from_iso8601(at),
         {:ok, uuid} <- Ecto.UUID.cast(id) do
      {datetime, uuid}
    else
      _ -> nil
    end
  end

  defp decode_client_order_cursor(_), do: nil

  def get_order(id) do
    Order
    |> Repo.get(id)
    |> Repo.preload([
      :client,
      :receipts,
      payments: :refunds,
      items: :modifiers,
      transitions: [:staff],
      deliveries: [:courier]
    ])
  end

  def client_cancellable?(%Order{} = order) do
    client_cancellable?(order, true) and client_cancellation_enabled?(order.branch_id)
  end

  def client_cancellable?(%Order{} = order, enabled?) do
    order.status == :created and not Delivest.Integrations.Crm.effective_managed?(order) and
      is_nil(order.channel) and
      (order.payment_method in [:cash, :card_offline] or order.awaiting_payment) and
      is_nil(order.deleted_at) and enabled?
  end

  def client_cancellation_settings([]), do: %{}

  def client_cancellation_settings(orders) do
    ids = orders |> Enum.map(& &1.branch_id) |> Enum.uniq()

    BranchInfo
    |> where([info], info.branch_id in ^ids)
    |> Repo.all()
    |> Map.new(fn info -> {info.branch_id, cancellation_enabled?(info.fulfillment)} end)
  end

  defp client_cancellation_enabled?(branch_id) do
    BranchInfo
    |> where([info], info.branch_id == ^branch_id)
    |> Repo.one()
    |> case do
      nil -> true
      info -> cancellation_enabled?(info.fulfillment)
    end
  end

  defp cancellation_enabled?(%{client_cancellation: false}), do: false
  defp cancellation_enabled?(_), do: true

  def payment_link(session_id, client_id, order_id, fallback? \\ false) do
    with {:ok, id} <- Ecto.UUID.cast(order_id),
         %Order{awaiting_payment: true, status: :created} = order <-
           Order
           |> where([o], o.id == ^id and is_nil(o.deleted_at))
           |> where(^owner_filter(session_id, client_id))
           |> Repo.one() || {:error, :not_found} do
      case fallback? do
        :retry when is_binary(client_id) -> Delivest.Payments.retry_online(order)
        :retry -> {:error, :not_found}
        true -> Delivest.Payments.fallback_online(order)
        false -> Delivest.Payments.start_online(order)
      end
    else
      %Order{} -> {:error, :not_awaiting}
      :error -> {:error, :not_found}
      error -> error
    end
  end

  def cancel_by_client(session_id, client_id, order_id) do
    with {:ok, id} <- Ecto.UUID.cast(order_id),
         %Order{} = order <-
           Order
           |> where([o], o.id == ^id and is_nil(o.deleted_at))
           |> where(^owner_filter(session_id, client_id))
           |> Repo.one() || {:error, :not_found},
         true <- client_cancellable?(order) || {:error, :not_cancellable} do
      advance_order(order, :cancelled, :client,
        attrs: %{"cancel_reason" => "client"},
        reason: nil
      )
    else
      :error -> {:error, :not_found}
      error -> error
    end
  end

  def cancel_order(%Order{} = order, by, attrs) do
    attrs = Filter.normalize_params(attrs)

    advance_order(order, :cancelled, by,
      attrs: Map.take(attrs, ["cancel_reason", "cancel_note"]),
      reason: blank_to_nil(attrs["cancel_note"])
    )
  end

  def update_payment_method(order, attrs, actor \\ :system)

  def update_payment_method(%Order{} = order, attrs, actor) do
    changeset = Order.payment_changeset(order, Filter.normalize_params(attrs))

    case OrderLock.check(
           order,
           {:payment_method, Ecto.Changeset.get_field(changeset, :payment_method)}
         ) do
      :ok -> change_payment_method(order, changeset, actor)
      error -> Audit.track(error, actor, "order.details_changed")
    end
  end

  defp change_payment_method(order, changeset, actor) do
    changeset
    |> persist([:order, :updated], fn repo, updated ->
      with {:ok, _payments} <- Delivest.Payments.sync(repo, updated),
           do: OrderEvents.updated(repo, order, updated, actor)
    end)
    |> Audit.track(actor, "order.details_changed", metadata: changeset.changes)
  end

  def acknowledge_branch_cancel(staff, branch_id, order_id) do
    with :ok <- Delivest.Identity.authorize(staff, "orders.update", branch_id),
         {:ok, uuid} <- Ecto.UUID.cast(order_id),
         %Order{} = order <- Repo.get_by(Order, id: uuid, branch_id: branch_id) do
      acknowledge_cancel(order, staff)
    else
      {:error, :forbidden} -> {:error, :forbidden}
      _ -> {:error, :order_not_found}
    end
  end

  def list_unacknowledged_cancellations(branch_id) do
    since = DateTime.add(DateTime.utc_now(), -1, :day)

    Order
    |> where([o], o.branch_id == ^branch_id and o.status == :cancelled and is_nil(o.deleted_at))
    |> where([o], is_nil(o.cancel_acknowledged_at) and o.updated_at >= ^since)
    |> join(:inner, [o], t in OrderTransition,
      on:
        t.order_id == o.id and t.to == :cancelled and t.source == :channel and
          is_nil(t.reverted_at)
    )
    |> distinct(true)
    |> order_by([o], asc: o.updated_at)
    |> Repo.all()
  end

  def update_order_crm(%Order{} = order, attrs) do
    order
    |> Order.crm_changeset(attrs)
    |> persist([:order, :updated])
  end

  @doc """
  Marks only unsent CRM orders whose former delivery jobs have stopped.

  The caller cancels stale jobs in the same transaction before invoking this command.
  The job predicate prevents a concurrent or already executing delivery from being
  labelled safe to resend.
  """
  def mark_crm_route_changed(branch_id, [], sync_worker, alert)
      when is_binary(branch_id) and is_binary(sync_worker) and is_binary(alert) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "CRM route change requires a transaction")

    []
  end

  def mark_crm_route_changed(branch_id, order_ids, sync_worker, alert)
      when is_binary(branch_id) and is_list(order_ids) and is_binary(sync_worker) and
             is_binary(alert) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "CRM route change requires a transaction")

    %{rows: rows} =
      Repo.query!(
        """
        UPDATE orders
        SET crm = jsonb_set(jsonb_set(crm, '{alert}', to_jsonb($4::text), true),
                              '{last_error}', to_jsonb($4::text), true)
        WHERE branch_id = $1 AND crm->>'status' = 'pending'
          AND id::text = ANY($2::text[])
          AND NOT EXISTS (
            SELECT 1 FROM oban_jobs j
            WHERE j.worker = $3
              AND j.args->>'order_id' = orders.id::text
              AND j.state IN ('available', 'scheduled', 'retryable', 'executing')
          )
        RETURNING id
        """,
        [Ecto.UUID.dump!(branch_id), order_ids, sync_worker, alert]
      )

    Enum.map(rows, fn [id] -> Ecto.UUID.load!(id) end)
  end

  def update_order_channel(%Order{} = order, attrs) do
    order
    |> Order.channel_changeset(attrs)
    |> persist([:order, :updated])
  end

  def soft_delete_order(%Order{} = order, actor \\ :system) do
    order
    |> Order.changeset(%{deleted_at: DateTime.truncate(DateTime.utc_now(), :second)})
    |> persist([:order, :deleted], &OrderEvents.deleted(&1, &2, actor))
    |> Audit.track(actor, "order.deleted")
  end

  def owner_filter(nil, nil), do: dynamic([o], false)

  def owner_filter(session_id, nil),
    do: dynamic([o], o.guest_session_access and o.session_id == ^session_id)

  def owner_filter(nil, client_id), do: dynamic([o], o.client_id == ^client_id)

  def owner_filter(session_id, client_id),
    do:
      dynamic(
        [o],
        o.client_id == ^client_id or (o.guest_session_access and o.session_id == ^session_id)
      )

  def owned_by?(%Order{client_id: client_id}, _session_id, client_id)
      when is_binary(client_id),
      do: true

  def owned_by?(
        %Order{guest_session_access: true, session_id: session_id},
        session_id,
        _client_id
      )
      when is_binary(session_id),
      do: true

  def owned_by?(%Order{}, _session_id, _client_id), do: false

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp active_hours, do: Application.get_env(:delivest, :active_order_hours, 7)

  defp persist(changeset, event) do
    changeset
    |> Repo.update()
    |> Notifier.publish(event)
  end

  defp persist(changeset, event, emit) do
    Repo.transaction(fn ->
      with {:ok, order} <- Repo.update(changeset),
           {:ok, _event} <- emit.(Repo, order) do
        order
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Notifier.publish(event)
  end
end
