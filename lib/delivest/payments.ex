defmodule Delivest.Payments do
  import Ecto.Query

  alias Delivest.Couriers.Delivery
  alias Delivest.Identity
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.{BranchInfo, PaymentSettings}
  alias Delivest.Identity.Staff
  alias Delivest.Integrations.Yookassa
  alias Delivest.Oms
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Payment, Refund}
  alias Delivest.Payments.{Online, SavedMethods}
  alias Delivest.Repo

  @offline %{cash: :cash, card_offline: :card}
  @open [:pending, :authorized]

  @type balance :: :unpaid | :partially_paid | :paid | :overpaid | :refunded

  def settings(%Branch{info: %BranchInfo{payments: %PaymentSettings{} = payments}}), do: payments

  def settings(%Branch{id: id}) do
    case Identity.get_branch(id, preload: :info) do
      {:ok, %Branch{info: %BranchInfo{payments: %PaymentSettings{} = payments}}} -> payments
      _ -> %PaymentSettings{}
    end
  end

  def enabled_methods(%Branch{} = branch),
    do: branch |> settings() |> PaymentSettings.enabled(Yookassa.ready?())

  def skip_confirmation_call?(branch_id),
    do: %Branch{id: branch_id} |> settings() |> Map.fetch!(:skip_confirmation_call)

  def prepare_checkout_context(params, client, replay?) when is_function(replay?, 0) do
    save? = params["save_payment_method"] == true
    method_id = params["saved_payment_method_id"]

    cond do
      params["save_payment_method"] not in [nil, false, true] ->
        {:error, :saved_payment_method_conflict}

      not save? and is_nil(method_id) ->
        {:ok, nil}

      save? and not is_nil(method_id) ->
        {:error, :saved_payment_method_conflict}

      is_nil(client) ->
        {:error, :client_auth_required}

      params["payment_method"] != "online" ->
        {:error, :saved_payment_method_conflict}

      replay?.() ->
        {:ok, nil}

      not SavedMethods.enabled?() ->
        {:error, :saved_payment_methods_disabled}

      save? ->
        {:ok,
         %{
           "save_payment_method" => true,
           "shop_id" => Yookassa.get_settings().shop_id,
           "client_id" => client.id,
           "consent_version" => 1,
           "consented_at" => DateTime.utc_now(:microsecond) |> DateTime.to_iso8601()
         }}

      is_nil(params["expected_total"]) or is_nil(params["confirmed_payment_total"]) ->
        {:error, :expected_total_required}

      true ->
        shop_id = Yookassa.get_settings().shop_id

        case SavedMethods.active(client.id, shop_id, method_id) do
          nil ->
            if replay?.(), do: {:ok, nil}, else: {:error, :saved_payment_method_not_found}

          _ ->
            {:ok,
             %{
               "saved_payment_method_id" => method_id,
               "shop_id" => shop_id,
               "client_id" => client.id
             }}
        end
    end
  end

  def start_online(order), do: Online.start(order)
  def retry_online(order), do: Online.retry(order)
  def fallback_online(order), do: Online.fallback(order)
  def abandon_online(order), do: Online.abandon(order)
  def confirm_online(remote), do: Online.apply_remote(remote)

  def capture_online(
        %Order{id: id, branch_id: branch_id} = order,
        %Payment{order_id: id, branch_id: branch_id} = payment
      ),
      do: Online.capture(order, payment)

  def capture_online(_order, _payment), do: {:error, :payment_order_mismatch}
  def cancel_online(payment), do: Online.release(payment)

  @doc "Marks the receipt's paid payments fiscalized within the caller's transaction."
  def mark_fiscalized(%{
        status: :done,
        kind: :sell,
        order_id: order_id,
        branch_id: branch_id,
        payment_ids: ids
      })
      when is_list(ids) do
    payments =
      Repo.all(
        from(p in Payment,
          where: p.id in ^ids and p.order_id == ^order_id and p.branch_id == ^branch_id,
          order_by: [asc: p.id],
          lock: "FOR UPDATE"
        )
      )

    if length(ids) == length(Enum.uniq(ids)) and length(payments) == length(ids) and
         Enum.all?(payments, &(&1.status == :paid and &1.fiscalized_by in [nil, :none, :us])) do
      unmarked = for payment <- payments, payment.fiscalized_by != :us, do: payment.id

      if unmarked == [],
        do: {0, nil},
        else:
          Repo.update_all(from(p in Payment, where: p.id in ^unmarked), set: [fiscalized_by: :us])
    else
      Repo.rollback(:payment_receipt_mismatch)
    end
  end

  def mark_fiscalized(_receipt), do: {:error, :payment_receipt_mismatch}

  def list(order_id) do
    Repo.all(
      from(p in Payment,
        where: p.order_id == ^order_id,
        order_by: [asc: p.inserted_at],
        preload: :refunds
      )
    )
  end

  @doc "Paged branch payment register; date bounds are interpreted in branch local time."
  def list_branch_page(branch_id, params) do
    page = positive_int(params["page"], 1)
    page_size = Delivest.Pagination.size(params["page_size"])

    status =
      if params["status"] in ~w(pending authorized paid failed cancelled),
        do: String.to_existing_atom(params["status"])

    search = params["search"] |> payment_search() |> String.trim() |> String.slice(0, 100)
    zone = Delivest.LocalTime.timezone(branch_id)

    query =
      from(p in Payment,
        join: o in Order,
        on: o.id == p.order_id,
        where: p.branch_id == ^branch_id
      )

    query = if status, do: where(query, [p], p.status == ^status), else: query

    query =
      if search == "",
        do: query,
        else:
          where(
            query,
            [p, o],
            ilike(o.number, ^"%#{search}%") or ilike(p.external_id, ^"%#{search}%")
          )

    query = payment_date_filter(query, :from, params["from"], zone)
    query = payment_date_filter(query, :to, params["to"], zone)
    total = Repo.aggregate(query, :count, :id)
    pages = max(1, ceil(total / page_size))
    page = min(page, pages)

    rows =
      query
      |> order_by([p], desc: p.inserted_at, desc: p.id)
      |> limit(^page_size)
      |> offset(^(page_size * (page - 1)))
      |> select([p, o], {p, o.number})
      |> Repo.all()

    {rows, %{page: page, page_size: page_size, pages: pages, total: total}}
  end

  defp payment_date_filter(query, _edge, value, _zone) when not is_binary(value), do: query

  defp payment_date_filter(query, edge, value, zone) do
    case Date.from_iso8601(value) do
      {:ok, date} when edge == :from ->
        from_utc = Delivest.LocalTime.start_of_day_utc(date, zone)
        where(query, [p], p.inserted_at >= ^from_utc)

      {:ok, date} ->
        to_utc = Delivest.LocalTime.end_of_day_utc(date, zone)
        where(query, [p], p.inserted_at <= ^to_utc)

      _ ->
        query
    end
  end

  defp payment_search(value) when is_binary(value), do: value
  defp payment_search(_), do: ""

  defp positive_int(value, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> number
      _ -> fallback
    end
  end

  defp positive_int(value, _fallback) when is_integer(value) and value > 0, do: value
  defp positive_int(_, fallback), do: fallback

  @spec balance(Order.t()) :: balance()
  def balance(%Order{} = order), do: balance(order.total_amount, list(order.id))

  @spec balance(integer(), [Payment.t()]) :: balance()
  def balance(total, payments) do
    paid = paid(payments)
    net = paid - refunded(payments)

    cond do
      paid == 0 and total > 0 -> :unpaid
      net == 0 and paid > 0 -> :refunded
      net < total -> :partially_paid
      net == total -> :paid
      true -> :overpaid
    end
  end

  def due(%Order{} = order) do
    payments = list(order.id)
    order.total_amount - paid(payments) + refunded(payments)
  end

  def open(repo, %Order{} = order, opts \\ []) do
    cond do
      order.awaiting_payment ->
        insert(repo, order, :system, %{
          method: :online,
          amount: order.total_amount,
          status: :pending,
          provider: "yookassa",
          details: opts[:payment_context] || %{}
        })

      opts[:paid_online] && order.channel ->
        insert(repo, order, :channel, %{
          method: :aggregator,
          amount: order.total_amount,
          status: :paid,
          provider: order.source,
          fiscalized_by: :aggregator,
          paid_at: DateTime.utc_now(:second)
        })

      method = @offline[order.payment_method] ->
        expect(repo, order, method, opts[:cash_given])

      true ->
        {:ok, nil}
    end
  end

  def sync(repo, %Order{} = order) do
    payments = repo.all(from(p in Payment, where: p.order_id == ^order.id, preload: :refunds))

    with {:ok, _adjusted} <- adjust_online(repo, order, payments) do
      sync_offline(repo, order, payments)
    end
  end

  defp adjust_online(repo, order, payments) do
    payments
    |> Enum.filter(&(&1.method == :online and &1.provider == "yookassa"))
    |> each(&adjust_online_payment(repo, order, &1))
  end

  defp adjust_online_payment(repo, order, %Payment{status: :authorized} = payment) do
    target = min(order.total_amount, get_in(payment.details, ["hold_amount"]) || payment.amount)

    if target > 0 and target != payment.amount,
      do: payment |> Payment.resize_changeset(target) |> repo.update(),
      else: {:ok, payment}
  end

  defp adjust_online_payment(_repo, order, %Payment{status: :paid} = payment) do
    excess = payment.amount - taken(payment.id) - order.total_amount

    if excess > 0 and not order.awaiting_payment do
      with {:ok, _refund} <- refund(payment, excess, %{reason: "order changed"}),
           do: {:ok, payment}
    else
      {:ok, payment}
    end
  end

  defp adjust_online_payment(_repo, _order, payment), do: {:ok, payment}

  defp sync_offline(repo, order, payments) do
    pending = Enum.find(payments, &(&1.status == :pending and &1.method in [:cash, :card]))
    due = order.total_amount - paid(payments) + refunded(payments)
    method = @offline[order.payment_method]

    cond do
      pending && (due <= 0 or is_nil(method)) ->
        move(repo, order, pending, :cancelled, :system)

      pending ->
        cash_given =
          if method == :cash and (pending.cash_given || 0) >= due, do: pending.cash_given

        pending
        |> Payment.amount_changeset(%{amount: due, method: method, cash_given: cash_given})
        |> repo.update()

      method && due > 0 && order.status not in [:completed, :cancelled] ->
        expect(repo, order, method, nil)

      true ->
        {:ok, nil}
    end
  end

  def collect(repo, %Order{} = order, by), do: settle(repo, order, by)

  def advance(repo, %Order{} = order, %Payment{} = payment, to, by, attrs \\ %{}),
    do: move(repo, order, payment, to, by, attrs)

  def capture_amount_valid?(%Payment{amount: amount}, amount), do: true

  def capture_amount_valid?(
        %Payment{status: :authorized, amount: expected, details: details},
        amount
      )
      when is_integer(amount) and amount > expected do
    hold = get_in(details, ["hold_amount"])
    is_integer(hold) and amount <= hold
  end

  def capture_amount_valid?(_payment, _amount), do: false

  @doc "Records a confirmed online capture under the coordinator's order and payment locks."
  def record_online_capture(
        _repo,
        %Order{id: id, branch_id: branch_id},
        %Payment{order_id: id, branch_id: branch_id, status: :paid} = payment,
        amount
      ) do
    if payment.amount == amount, do: {:ok, payment}, else: {:error, :amount_mismatch}
  end

  def record_online_capture(
        repo,
        %Order{id: id, branch_id: branch_id} = order,
        %Payment{order_id: id, branch_id: branch_id, status: status} = payment,
        amount
      )
      when status in [:pending, :authorized, :cancelled] and
             is_integer(amount) and amount > 0 do
    if capture_amount_valid?(payment, amount) do
      updated =
        if payment.amount == amount,
          do: {:ok, payment},
          else: payment |> Payment.resize_changeset(amount) |> repo.update()

      with {:ok, payment} <- updated do
        advance(repo, order, payment, :paid, :system, %{
          paid_at: DateTime.utc_now(:second),
          fiscalized_by: if(order.crm, do: :crm)
        })
      end
    else
      {:error, :amount_mismatch}
    end
  end

  def record_online_capture(_repo, _order, _payment, _amount),
    do: {:error, :payment_order_mismatch}

  def on_status(_repo, _order, [], _by), do: {:ok, nil}

  def on_status(repo, %Order{} = order, steps, by) do
    case List.last(steps) do
      {_from, :completed} -> settle(repo, order, by)
      {_from, :cancelled} -> cancel_open(repo, order, by)
      _step -> {:ok, nil}
    end
  end

  def reopenable?(%Payment{} = payment) do
    payment.status == :paid and payment.method in [:cash, :card] and is_nil(payment.settlement_id) and
      payment.fiscalized_by in [nil, :none] and
      Enum.all?(payment.refunds, &(&1.status == :failed))
  end

  def reopen(repo, %Order{} = order, by) do
    repo.all(from(p in Payment, where: p.order_id == ^order.id, preload: :refunds))
    |> Enum.filter(&reopenable?/1)
    |> each(&move(repo, order, &1, :pending, by, %{paid_at: nil, collected_by_id: nil}))
  end

  def refund_left(%Payment{} = payment), do: payment.amount - taken(payment.id)

  @doc "Creates one refund per caller-supplied UUID, returning the same refund on retry."
  def refund_once(%Payment{} = payment, amount, key, attrs \\ %{}, by \\ :system)
      when is_map(attrs) do
    case Ecto.UUID.cast(key) do
      {:ok, id} ->
        result =
          Repo.transaction(fn ->
            locked = Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))
            refund_once_locked(locked, amount, attrs, by, id)
          end)

        case result do
          {:error, %Ecto.Changeset{}} = error ->
            if Repo.get(Refund, id), do: {:error, :refund_key_conflict}, else: error

          other ->
            other
        end

      :error ->
        {:error, :invalid_refund_key}
    end
  end

  defp refund_once_locked(payment, amount, attrs, by, id) do
    case Repo.get(Refund, id) do
      %Refund{payment_id: payment_id, amount: existing_amount} = refund
      when payment_id == payment.id and existing_amount == amount ->
        if refund.reason == (Map.get(attrs, :reason) || Map.get(attrs, "reason")),
          do: refund,
          else: Repo.rollback(:refund_key_conflict)

      %Refund{} ->
        Repo.rollback(:refund_key_conflict)

      nil ->
        case refund_locked(payment, amount, attrs, by, id) do
          {:ok, refund} -> refund
          {:error, reason} -> Repo.rollback(reason)
        end
    end
  end

  def refund(payment, amount, attrs \\ %{}, by \\ :system)

  def refund(%Payment{status: :paid} = payment, amount, attrs, by) do
    Repo.transaction(fn ->
      payment = Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))

      case refund_locked(payment, amount, attrs, by, nil) do
        {:ok, refund} -> refund
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def refund(%Payment{}, _amount, _attrs, _by), do: {:error, :not_paid}

  defp refund_locked(%Payment{status: :paid} = payment, amount, attrs, by, id) do
    left = payment.amount - taken(payment.id)
    instant? = payment.method in [:cash, :card]

    with :ok <- check_amount(amount, left),
         {:ok, refund} <- insert_refund(payment, amount, attrs, by, instant?, id),
         :ok <- enqueue_remote(payment, refund),
         order = Repo.get!(Order, payment.order_id),
         {:ok, _event} <- event(Repo, order, payment, "refund", by) do
      {:ok, refund}
    end
  end

  defp refund_locked(_payment, _amount, _attrs, _by, _id), do: {:error, :not_paid}

  defp settle(repo, order, by) do
    payments = repo.all(from(p in Payment, where: p.order_id == ^order.id, preload: :refunds))
    open = Enum.filter(payments, &(&1.status in @open))
    attrs = Map.put(collector(repo, order, by), :paid_at, DateTime.utc_now(:second))
    move_attrs = Map.take(attrs, [:paid_at, :collected_by_id])

    offline = Enum.filter(open, &(&1.method in [:cash, :card]))

    with {:ok, _moved} <- each(offline, &move(repo, order, &1, :paid, by, move_attrs)) do
      due =
        order.total_amount - paid(payments) - Enum.sum(Enum.map(open, & &1.amount)) +
          refunded(payments)

      case @offline[order.payment_method] do
        method when is_atom(method) and not is_nil(method) and due > 0 ->
          insert(repo, order, by, Map.merge(attrs, %{method: method, amount: due, status: :paid}))

        _none ->
          {:ok, nil}
      end
    end
  end

  defp collector(repo, order, by) do
    case staff_id(by) do
      nil -> courier(repo, order.id)
      id -> %{collected_by_id: id}
    end
  end

  defp courier(repo, order_id) do
    query =
      from(d in Delivery,
        where: d.order_id == ^order_id and d.status in [:picked_up, :delivered],
        order_by: [desc: d.inserted_at],
        limit: 1,
        select: {d.provider, d.courier_id}
      )

    case repo.one(query) do
      {:staff, courier_id} -> %{collected_by_id: courier_id}
      {:yandex, _courier_id} -> %{collected_by_id: nil, provider: "yandex_delivery"}
      _none -> %{collected_by_id: nil}
    end
  end

  defp cancel_open(repo, order, by) do
    repo.all(from(p in Payment, where: p.order_id == ^order.id and p.status in ^@open))
    |> each(&move(repo, order, &1, :cancelled, by))
  end

  defp expect(repo, order, method, cash_given) do
    insert(repo, order, :system, %{
      method: method,
      amount: order.total_amount,
      status: :pending,
      cash_given: if(method == :cash and (cash_given || 0) >= order.total_amount, do: cash_given)
    })
  end

  defp insert(_repo, %Order{total_amount: total}, _by, _attrs) when total <= 0, do: {:ok, nil}

  defp insert(repo, order, by, attrs) do
    params = Map.merge(attrs, %{order_id: order.id, branch_id: order.branch_id})

    with {:ok, payment} <- %Payment{} |> Payment.changeset(params) |> repo.insert(),
         {:ok, _event} <- event(repo, order, payment, "created", by) do
      {:ok, payment}
    end
  end

  defp move(repo, order, payment, to, by, attrs \\ %{}) do
    with {:ok, payment} <- payment |> Payment.move_changeset(to, attrs) |> repo.update(),
         {:ok, _event} <- event(repo, order, payment, to, by) do
      {:ok, payment}
    end
  end

  defp insert_refund(payment, amount, attrs, by, instant?, id) do
    %Refund{}
    |> maybe_refund_id(id)
    |> Refund.changeset(
      Map.merge(%{reason: Map.get(attrs, :reason) || Map.get(attrs, "reason")}, %{
        payment_id: payment.id,
        order_id: payment.order_id,
        amount: amount,
        status: if(instant?, do: :succeeded, else: :pending),
        provider:
          if(payment.method == :online and payment.provider == "yookassa", do: "yookassa"),
        refunded_at: if(instant?, do: DateTime.utc_now(:second)),
        refunded_by_id: staff_id(by)
      })
    )
    |> Repo.insert()
  end

  defp maybe_refund_id(refund, nil), do: refund
  defp maybe_refund_id(refund, id), do: %{refund | id: id}

  defp enqueue_remote(%Payment{method: :online, provider: "yookassa"}, %Refund{} = refund) do
    case %{refund_id: refund.id}
         |> Delivest.Payments.Online.RefundWorker.new()
         |> Oban.insert() do
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp enqueue_remote(_payment, _refund), do: :ok

  defp check_amount(amount, left) when is_integer(amount) and amount > 0 and amount <= left,
    do: :ok

  defp check_amount(_amount, _left), do: {:error, :refund_too_large}

  defp taken(payment_id) do
    Repo.one(
      from(r in Refund,
        where: r.payment_id == ^payment_id and r.status in [:pending, :succeeded],
        select: coalesce(sum(r.amount), 0)
      )
    )
  end

  defp event(repo, order, payment, change, by) do
    Oms.record_payment_event(repo, order, payment, change, by)
  end

  defp each(list, fun) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, result} -> {:cont, {:ok, [result | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  defp paid(payments),
    do: payments |> Enum.filter(&(&1.status == :paid)) |> Enum.map(& &1.amount) |> Enum.sum()

  defp refunded(payments) do
    payments
    |> Enum.flat_map(&loaded_refunds/1)
    |> Enum.filter(&(&1.status == :succeeded))
    |> Enum.map(& &1.amount)
    |> Enum.sum()
  end

  defp loaded_refunds(%Payment{refunds: refunds}) when is_list(refunds), do: refunds
  defp loaded_refunds(_payment), do: []

  defp staff_id(%Staff{id: id}), do: id
  defp staff_id(by), do: by |> Oms.staff_actor() |> then(&(&1 && &1.id))
end
