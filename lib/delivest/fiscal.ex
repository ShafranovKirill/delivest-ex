defmodule Delivest.Fiscal do
  import Ecto.Query

  require Logger

  alias Delivest.{Audit, Identity, Repo}
  alias Delivest.Fiscal.{BranchSettings, Builder, PollWorker, Receipt, RefundWorker}
  alias Delivest.Fiscal.{RegisterWorker, Registry}
  alias Delivest.Identity.Branch
  alias Delivest.Integrations.StaffAccess
  alias Delivest.Net.Product
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Payment, Refund}

  @poll_seconds 300

  def settings(branch_id) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, %Branch{info: %{fiscal: %BranchSettings{} = settings}}} -> settings
      _ -> %BranchSettings{}
    end
  end

  def change_settings(%BranchSettings{} = settings, attrs \\ %{}),
    do: BranchSettings.changeset(settings, attrs)

  def update_settings(staff, branch_id, attrs) do
    previous = settings(branch_id)

    with {:ok, branch} <- Identity.get_branch(branch_id, preload: :info),
         {:ok, branch} <- Identity.update_integrations(staff, branch, %{"fiscal" => attrs}) do
      settings = branch.info.fiscal

      Delivest.Integrations.Health.invalidate_on_change(
        :atol,
        branch_id,
        previous.atol,
        settings.atol,
        [:login, :password, :group_code]
      )

      {:ok, settings}
    else
      {:error, :info, changeset} -> {:error, Ecto.Changeset.get_change(changeset, :fiscal)}
      {:error, _step, changeset} -> {:error, changeset}
      error -> error
    end
  end

  def health_check(branch_id) do
    settings = settings(branch_id)

    with true <- StaffAccess.allowed?(:atol) || {:error, :disabled},
         {:ok, module} <- Registry.fetch(settings.provider),
         %{} = provider_settings <- Map.get(settings, module.key()) || {:error, :missing_settings} do
      module.health_check(provider_settings)
    end
  end

  def list(order_id),
    do:
      Repo.all(from(r in Receipt, where: r.order_id == ^order_id, order_by: [asc: r.inserted_at]))

  def get(id), do: Repo.get(Receipt, id)

  def sale_receipt(order_id),
    do:
      Repo.one(
        from(r in Receipt,
          where: r.order_id == ^order_id and r.kind == :sell and r.status != :fail,
          order_by: [desc: r.inserted_at],
          limit: 1
        )
      )

  def qr_svg(url) when is_binary(url),
    do: url |> EQRCode.encode() |> EQRCode.svg(width: 220, viewbox: true)

  def list_branch(branch_id, status \\ nil, limit \\ 200) do
    from(r in Receipt,
      join: o in Order,
      on: o.id == r.order_id,
      where: r.branch_id == ^branch_id,
      order_by: [desc: r.inserted_at],
      limit: ^limit,
      select: {r, o.number}
    )
    |> by_status(status, branch_id)
    |> Repo.all()
  end

  @doc "Paged branch receipt list for the staff register; dates use branch-local days."
  def list_branch_page(branch_id, params) do
    page = positive_int(params["page"], 1)
    page_size = positive_int(params["page_size"], 25)
    page_size = if page_size in [25, 50, 100], do: page_size, else: 25

    status =
      if params["status"] in ~w(problem pending wait done fail),
        do: String.to_existing_atom(params["status"])

    search = params["search"] |> scalar() |> String.trim() |> String.slice(0, 100)
    zone = Delivest.LocalTime.timezone(branch_id)

    query =
      from(r in Receipt,
        join: o in Order,
        on: o.id == r.order_id,
        where: r.branch_id == ^branch_id
      )
      |> by_status(status, branch_id)
      |> receipt_date_filter(:from, params["from"], zone)
      |> receipt_date_filter(:to, params["to"], zone)

    query =
      if search == "", do: query, else: where(query, [_r, o], ilike(o.number, ^"%#{search}%"))

    total = Repo.aggregate(query, :count, :id)
    pages = max(1, ceil(total / page_size))
    page = min(page, pages)

    receipts =
      query
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(^page_size)
      |> offset(^(page_size * (page - 1)))
      |> select([r, o], {r, o.number})
      |> Repo.all()

    {receipts, %{page: page, page_size: page_size, pages: pages, total: total}}
  end

  defp receipt_date_filter(query, _edge, value, _zone) when not is_binary(value), do: query

  defp receipt_date_filter(query, edge, value, zone) do
    case Date.from_iso8601(value) do
      {:ok, date} when edge == :from ->
        from_utc = Delivest.LocalTime.start_of_day_utc(date, zone)
        where(query, [r], r.inserted_at >= ^from_utc)

      {:ok, date} ->
        to_utc = Delivest.LocalTime.end_of_day_utc(date, zone)
        where(query, [r], r.inserted_at <= ^to_utc)

      _ ->
        query
    end
  end

  defp positive_int(value, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> number
      _ -> fallback
    end
  end

  defp positive_int(value, _fallback) when is_integer(value) and value > 0, do: value
  defp positive_int(_, fallback), do: fallback
  defp scalar(value) when is_binary(value), do: value
  defp scalar(_), do: ""

  defp by_status(query, :problem, branch_id) do
    ids = from(r in pending_alerts_query(branch_id, DateTime.utc_now()), select: r.id)
    where(query, [r], r.id in subquery(ids))
  end

  defp by_status(query, status, _branch_id) when is_atom(status) and not is_nil(status),
    do: where(query, [r], r.status == ^status)

  defp by_status(query, _status, _branch_id), do: query

  def issue(%Order{} = order, payments, opts \\ []) do
    do_issue(order, payments, opts, false)
  end

  def globally_enabled?,
    do: Delivest.Franchise.SettingsStore.get_uncached().fiscal_enabled == true

  defp do_issue(%Order{} = order, payments, opts, existing_refund?) do
    settings = settings(order.branch_id)

    with true <- StaffAccess.allowed?(:atol) || {:error, :disabled},
         true <-
           (((settings.enabled and globally_enabled?()) or existing_refund?) and
              BranchSettings.own?(settings)) ||
             {:error, :not_own},
         {:ok, module} <- Registry.fetch(settings.provider),
         %{} <- Map.get(settings, module.key()) || {:error, :missing_settings},
         [_ | _] <- payments || {:error, :no_payments} do
      order = Repo.preload(order, [items: :modifiers], force: true)
      payment_ids = Keyword.get_lazy(opts, :payment_ids, fn -> payment_ids(payments) end)
      stage = Keyword.get(opts, :stage, :full_payment)
      kind = Keyword.get(opts, :kind, :sell)
      payments = Builder.payments(payments, stage, kind)

      built =
        Builder.build(order, settings,
          payments: payments,
          kind: kind,
          stage: stage,
          products: products(order),
          cashier: opts[:cashier]
        )

      %Receipt{}
      |> Receipt.changeset(%{
        order_id: order.id,
        branch_id: order.branch_id,
        payment_ids: payment_ids,
        refund_of_id: opts[:refund_of_id],
        payment_refund_id: opts[:payment_refund_id],
        issued_by_id: opts[:staff_id],
        kind: built.kind,
        stage: built.stage,
        provider: to_string(module.key()),
        amount: built.total
      })
      |> insert_with_body(module, built, Map.get(settings, module.key()))
    end
  end

  def enqueue_online_refund(%Refund{id: id}) do
    with {:ok, _job} <- %{"refund_id" => id} |> RefundWorker.new() |> Oban.insert(), do: :ok
  end

  def issue_online_refund(refund_id) do
    Repo.transaction(fn ->
      refund = Repo.one(from(r in Refund, where: r.id == ^refund_id, lock: "FOR UPDATE"))

      cond do
        not match?(%Refund{status: :succeeded}, refund) ->
          nil

        Repo.exists?(from(r in Receipt, where: r.payment_refund_id == ^refund_id)) ->
          nil

        true ->
          case refund_online(refund) do
            {:ok, receipt} -> receipt
            {:error, reason} -> Repo.rollback(reason)
          end
      end
    end)
  end

  defp refund_online(%Refund{} = refund) do
    order = Repo.get!(Order, refund.order_id)
    payment = Repo.get!(Payment, refund.payment_id)

    sales =
      from(r in Receipt,
        where: r.order_id == ^order.id and r.kind == :sell and ^payment.id in r.payment_ids,
        limit: 1
      )

    stage = if order.status == :completed, do: :full_payment, else: :full_prepayment

    case Repo.one(from(r in sales, where: r.status == :done and r.stage == ^stage)) do
      nil ->
        if Repo.exists?(sales) or own_online_receipts?(order),
          do: {:error, :sale_receipt_pending},
          else: {:ok, nil}

      %Receipt{} = sale ->
        if existing_sale?(sale, order) and payment.order_id == order.id do
          do_issue(
            order,
            [%{payment | amount: refund.amount}],
            [
              kind: :sell_refund,
              stage: sale.stage,
              refund_of_id: sale.id,
              payment_refund_id: refund.id,
              payment_ids: [payment.id]
            ],
            true
          )
        else
          {:error, :not_refundable}
        end
    end
  end

  defp own_online_receipts?(%Order{channel: nil, crm: nil, branch_id: branch_id}) do
    match?(%BranchSettings{enabled: true, mode: :own}, settings(branch_id)) and
      globally_enabled?()
  end

  defp own_online_receipts?(_order), do: false

  def retry(%Receipt{status: :fail} = receipt, staff) do
    if StaffAccess.allowed?(:atol),
      do: with_failed_receipt(receipt, &retry_enabled(&1, staff)),
      else: {:error, :disabled}
  end

  def retry(_receipt, _staff), do: {:error, :not_failed}

  defp with_failed_receipt(expected, action) do
    Repo.transact(fn ->
      receipt = lock_receipt(expected.id)

      if receipt.status == :fail and current_attempt?(receipt, expected, %{}) and
           not replaced_sale?(receipt),
         do: action.(receipt),
         else: {:error, :not_failed}
    end)
  end

  # Sales and corrections have distinct unique keys but resolve the same failure.
  defp replaced_sale?(%Receipt{kind: :sell} = receipt) do
    Repo.exists?(
      from(r in Receipt,
        where: r.order_id == ^receipt.order_id and r.stage == ^receipt.stage,
        where: r.kind in [:sell, :sell_correction] and r.status != :fail
      )
    )
  end

  defp replaced_sale?(_receipt), do: false

  defp retry_enabled(receipt, staff) do
    order = Repo.get!(Order, receipt.order_id)

    %Receipt{}
    |> Receipt.changeset(%{
      order_id: receipt.order_id,
      branch_id: receipt.branch_id,
      payment_ids: receipt.payment_ids,
      refund_of_id: receipt.refund_of_id,
      payment_refund_id: receipt.payment_refund_id,
      issued_by_id: staff.id,
      kind: receipt.kind,
      stage: receipt.stage,
      provider: receipt.provider,
      amount: receipt.amount
    })
    |> Ecto.Changeset.put_change(:request, receipt.request)
    |> insert_and_enqueue()
    |> tap(&audit(&1, staff, "fiscal.retried", order))
  end

  def correct(%Receipt{kind: :sell, status: :fail} = receipt, staff) do
    with true <- StaffAccess.allowed?(:atol) || {:error, :disabled},
         true <- Identity.admin_staff?(staff) || {:error, :forbidden},
         {:ok, module} <- Registry.fetch(receipt.provider) do
      with_failed_receipt(receipt, fn receipt ->
        order = Repo.get!(Order, receipt.order_id)

        %Receipt{}
        |> Receipt.changeset(%{
          order_id: receipt.order_id,
          branch_id: receipt.branch_id,
          payment_ids: receipt.payment_ids,
          issued_by_id: staff.id,
          kind: :sell_correction,
          stage: receipt.stage,
          provider: receipt.provider,
          amount: receipt.amount
        })
        |> Ecto.Changeset.put_change(:request, module.correction_body(receipt.request))
        |> insert_and_enqueue()
        |> tap(&audit(&1, staff, "fiscal.corrected", order))
      end)
    end
  end

  def correct(_receipt, _staff), do: {:error, :not_failed}

  def refund(%Receipt{kind: :sell, status: :done} = receipt, staff) do
    order = Repo.get!(Order, receipt.order_id)

    cond do
      not existing_sale?(receipt, order) ->
        {:error, :not_refundable}

      Repo.exists?(
        from(p in Payment, where: p.id in ^receipt.payment_ids and p.provider == "yookassa")
      ) ->
        {:error, :refund_online_payment}

      true ->
        do_refund(receipt, staff, order)
    end
  end

  def refund(_receipt, _staff), do: {:error, :not_refundable}

  defp do_refund(receipt, staff, order) do
    if Repo.exists?(
         from(r in Receipt, where: r.refund_of_id == ^receipt.id and r.status != :fail)
       ) do
      {:error, :already_refunded}
    else
      payments = receipt_payments(receipt)

      do_issue(
        order,
        payments,
        [
          kind: :sell_refund,
          refund_of_id: receipt.id,
          staff_id: staff.id,
          payment_ids: receipt.payment_ids
        ],
        true
      )
      |> tap(&audit(&1, staff, "fiscal.refunded", order))
    end
  end

  defp existing_sale?(%Receipt{kind: :sell, status: :done} = receipt, %Order{} = order) do
    receipt.order_id == order.id and receipt.branch_id == order.branch_id and
      receipt.provider == to_string(settings(order.branch_id).provider)
  end

  defp existing_sale?(_, _), do: false

  def register(%Receipt{} = receipt) do
    with true <- StaffAccess.allowed?(:atol) || {:error, :disabled},
         {:ok, module, settings} <- provider(receipt),
         {:ok, {:claimed, claimed}} <- claim_registration(receipt) do
      case module.register(claimed, claimed.request, settings) do
        {:ok, result} -> apply_result(claimed, result)
        {:error, {:atol, code, _}} = error when is_integer(code) -> error
        {:error, _reason} -> apply_result(claimed, %{status: :wait, error: claimed.error})
      end
    end
  end

  # Commit before the POST. A killed worker must leave a document awaiting
  # reconciliation, even when ATOL never returned a UUID.
  defp claim_registration(expected) do
    Repo.transaction(fn ->
      receipt = lock_receipt(expected.id)

      if receipt.status == :pending and current_attempt?(receipt, expected, %{}) do
        {:claimed,
         receipt
         |> Receipt.result_changeset(%{status: :wait, error: verification_message(receipt)})
         |> Repo.update!()}
      else
        receipt
      end
    end)
  end

  defp verification_message(receipt),
    do: "Проверьте чек в личном кабинете АТОЛ, external_id #{receipt.external_id || receipt.id}"

  def poll(%Receipt{} = receipt) do
    with true <- StaffAccess.allowed?(:atol) || {:error, :disabled},
         {:ok, module, settings} <- provider(receipt),
         {:ok, result} <- module.fetch(receipt, settings) do
      apply_result(receipt, result, poll: false)
    end
  end

  def handle_callback(provider, token, params) do
    with {:ok, module} <- Registry.fetch(provider),
         {:ok, uuid, result} <- module.parse_callback(params),
         %Receipt{} = receipt <- find_receipt(module, uuid, result) || {:error, :not_found},
         {:ok, _module, settings} <- provider(receipt),
         true <- valid_token?(module.callback_token(settings), token) || {:error, :not_found} do
      apply_result(receipt, result)
    end
  end

  def classify_error(%Receipt{provider: provider}, reason) do
    case Registry.fetch(provider) do
      {:ok, module} -> module.classify_error(reason)
      _ -> :permanent
    end
  end

  def registration_error(receipt, status, error, attempt) do
    apply_result(%{receipt | status: :wait}, %{status: status, error: error, attempts: attempt})
  end

  def apply_result(%Receipt{} = expected, result, opts \\ []) do
    Repo.transaction(fn ->
      receipt = lock_receipt(expected.id)

      if current_attempt?(receipt, expected, result) do
        case apply_locked_result(receipt, result, opts) do
          {:ok, updated} -> updated
          {:error, reason} -> Repo.rollback(reason)
        end
      else
        receipt
      end
    end)
  end

  defp lock_receipt(id), do: Repo.one!(from(r in Receipt, where: r.id == ^id, lock: "FOR UPDATE"))

  defp current_attempt?(receipt, expected, result) do
    key = receipt.external_id || receipt.id

    receipt.retries == expected.retries and key == (expected.external_id || expected.id) and
      (receipt.status == expected.status or
         (expected.status == :pending and receipt.status == :wait and result[:status] == :done)) and
      (receipt.uuid == expected.uuid or (is_nil(expected.uuid) and receipt.uuid == result[:uuid])) and
      result[:external_id] in [nil, key] and
      (is_nil(receipt.uuid) or result[:uuid] in [nil, receipt.uuid])
  end

  defp apply_locked_result(%Receipt{status: status} = receipt, _result, _opts)
       when status in [:done, :fail],
       do: {:ok, receipt}

  defp apply_locked_result(%Receipt{} = receipt, result, opts) do
    result =
      if result.status == :wait and is_nil(result[:uuid] || receipt.uuid),
        do: Map.put(result, :error, verification_message(receipt)),
        else: Map.put_new(result, :error, nil)

    with {:ok, updated} <- receipt |> Receipt.result_changeset(result) |> Repo.update() do
      if updated.status != :wait or
           (Keyword.get(opts, :poll, true) and is_binary(updated.uuid) and is_nil(receipt.uuid)) do
        after_result(updated)
      end

      {:ok, updated}
    end
  end

  def pending_alerts(branch_id, now \\ DateTime.utc_now()) do
    branch_id |> pending_alerts_query(now) |> order_by([r], desc: r.inserted_at) |> Repo.all()
  end

  defp pending_alerts_query(branch_id, now) do
    stale = DateTime.add(now, -600, :second)

    from(r in Receipt,
      as: :receipt,
      where: r.branch_id == ^branch_id,
      where: r.status == :fail or (r.status in [:pending, :wait] and r.inserted_at < ^stale),
      where:
        not exists(
          from(n in Receipt,
            where:
              n.order_id == parent_as(:receipt).order_id and
                (n.kind == parent_as(:receipt).kind or
                   (n.kind == :sell_correction and parent_as(:receipt).kind == :sell)),
            where:
              (is_nil(parent_as(:receipt).payment_refund_id) and is_nil(n.payment_refund_id)) or
                n.payment_refund_id == parent_as(:receipt).payment_refund_id,
            where:
              n.status in [:pending, :wait, :done] and
                n.inserted_at > parent_as(:receipt).inserted_at
          )
        )
    )
  end

  defp find_receipt(module, uuid, result) do
    Repo.get_by(Receipt, provider: to_string(module.key()), uuid: uuid) ||
      find_by_external_id(module, result[:external_id])
  end

  defp find_by_external_id(module, external_id) when is_binary(external_id) do
    matches =
      case Ecto.UUID.cast(external_id) do
        {:ok, id} ->
          dynamic(
            [r],
            r.external_id == ^external_id or
              (r.retries == 0 and is_nil(r.external_id) and r.id == ^id)
          )

        :error ->
          dynamic([r], r.external_id == ^external_id)
      end

    Repo.one(
      from(r in Receipt,
        where: r.provider == ^to_string(module.key()) and is_nil(r.uuid),
        where: ^matches,
        limit: 1
      )
    )
  end

  defp find_by_external_id(_module, _external_id), do: nil

  defp after_result(%Receipt{status: :wait} = receipt) do
    if StaffAccess.allowed?(:atol) do
      %{"receipt_id" => receipt.id}
      |> PollWorker.new(schedule_in: @poll_seconds)
      |> Oban.insert()
    end
  end

  defp after_result(%Receipt{status: :done, kind: :sell, payment_ids: [_ | _] = ids}) do
    Repo.update_all(from(p in Payment, where: p.id in ^ids), set: [fiscalized_by: :us])
  end

  defp after_result(%Receipt{status: :fail} = receipt),
    do: Logger.warning("fiscal receipt #{receipt.id} failed: #{receipt.error}")

  defp after_result(_receipt), do: :ok

  defp insert_with_body(changeset, module, built, settings) do
    receipt = Ecto.Changeset.apply_changes(changeset)
    receipt = %{receipt | id: Ecto.UUID.generate()}

    changeset
    |> Ecto.Changeset.put_change(:id, receipt.id)
    |> Ecto.Changeset.put_change(:request, json(module.body(receipt, built, settings)))
    |> insert_and_enqueue()
  end

  defp insert_and_enqueue(changeset) do
    Repo.transaction(fn ->
      with {:ok, receipt} <- Repo.insert(changeset),
           {:ok, _job} <- %{"receipt_id" => receipt.id} |> RegisterWorker.new() |> Oban.insert() do
        receipt
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp json(body), do: body |> Jason.encode!() |> Jason.decode!()

  defp provider(%Receipt{} = receipt) do
    settings = settings(receipt.branch_id)

    with {:ok, module} <- Registry.fetch(receipt.provider),
         %{} = provider_settings <- Map.get(settings, module.key()) || {:error, :missing_settings} do
      {:ok, module, provider_settings}
    end
  end

  defp valid_token?(expected, token) when is_binary(expected) and is_binary(token),
    do: Plug.Crypto.secure_compare(expected, token)

  defp valid_token?(_expected, _token), do: false

  defp products(order) do
    ids = order.items |> Enum.map(& &1.product_id) |> Enum.reject(&is_nil/1)

    from(p in Product, where: p.id in ^ids, select: {p.id, %{vat: p.vat, excise: p.excise}})
    |> Repo.all()
    |> Map.new()
  end

  defp payment_ids(payments),
    do: payments |> Enum.map(&Map.get(&1, :id)) |> Enum.filter(&is_binary/1)

  defp receipt_payments(%Receipt{request: %{"receipt" => %{"payments" => payments}}}) do
    types = %{0 => :cash, 1 => :card, 2 => :certificate}

    Enum.map(payments, fn %{"type" => type, "sum" => sum} ->
      %{method: Map.get(types, type, :card), amount: round(sum * 100)}
    end)
  end

  defp audit({:ok, receipt}, staff, action, order),
    do: Audit.record(staff, action, order, metadata: %{receipt_id: receipt.id})

  defp audit(_result, _staff, _action, _order), do: :ok
end
