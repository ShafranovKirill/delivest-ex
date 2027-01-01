defmodule Delivest.Payments.Online do
  alias Delivest.Oms
  alias Delivest.Oms.Order

  defdelegate start(order), to: Delivest.Payments.Online.Start
  defdelegate fallback(order), to: Delivest.Payments.Online.Start
  defdelegate retry_available?(order), to: Delivest.Payments.Online.Start
  defdelegate retry(order), to: Delivest.Payments.Online.Start

  def abandon(%Order{} = order) do
    Oms.advance_order(order, :cancelled, :system, attrs: %{cancel_reason: :not_paid})
  end

  defdelegate sync(external_id), to: Delivest.Payments.Online.Recovery
  defdelegate reconcile_payment(payment), to: Delivest.Payments.Online.Recovery

  defdelegate apply_remote(remote), to: Delivest.Checkout.PaymentConfirmation

  defdelegate send_refund(refund), to: Delivest.Payments.Online.Refunds
  defdelegate sync_refund(external_id), to: Delivest.Payments.Online.Refunds
  defdelegate reconcile_refund(refund, expected_id \\ nil), to: Delivest.Payments.Online.Refunds

  defdelegate capture(order, payment), to: Delivest.Payments.Online.Capture
  defdelegate capture_key(payment), to: Delivest.Payments.Online.Capture
  defdelegate request_capture(settings, key, id, amount), to: Delivest.Payments.Online.Capture
  defdelegate confirm_capture(order, id, remote), to: Delivest.Payments.Online.Capture
  defdelegate release(payment), to: Delivest.Payments.Online.Capture
  defdelegate prepare_release(event, payment), to: Delivest.Payments.Online.Capture
  defdelegate request_release(claim, settings), to: Delivest.Payments.Online.Capture
  defdelegate finish_release(event, claim, result), to: Delivest.Payments.Online.Capture
end

defmodule Delivest.Checkout.PaymentConfirmation do
  @moduledoc "Applies a provider payment result atomically, then dispatches committed order effects."

  import Ecto.Query
  require Logger

  alias Delivest.Integrations.Yookassa.Api
  alias Delivest.Oms
  alias Delivest.Oms.Order
  alias Delivest.Payments
  alias Delivest.Payments.Online
  alias Delivest.Payments.Online.Response
  alias Delivest.Payments.{Payment, SavedMethods}
  alias Delivest.Repo

  def apply_remote(remote, open_after_payment \\ &Oms.open_after_payment/2)
      when is_function(open_after_payment, 2) do
    with {:ok, %{"id" => id, "status" => status} = remote} <-
           Response.normalize_payment(remote) do
      Repo.transaction(fn ->
        with %Payment{} = found <- Repo.get_by(Payment, provider: "yookassa", external_id: id),
             %Order{} = order <- locked_order(found.order_id),
             %Payment{} = payment <- locked(id),
             {:ok, amount} <- check_amount(payment, remote),
             :ok <- check_payment_recipient(payment, remote),
             :ok <- maybe_save_method(payment, remote),
             {:ok, changed} <- move(order, payment, status, amount, open_after_payment) do
          {order, changed}
        else
          nil -> Repo.rollback(:payment_not_found)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, {order, changed}} ->
          publish(order, changed)
          {:ok, changed}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp move(
         %Order{status: :cancelled} = order,
         %Payment{status: :pending} = payment,
         "waiting_for_capture",
         _amount,
         _open_after_payment
       ) do
    with {:ok, cancelled} <- Payments.advance(Repo, order, payment, :cancelled, :system) do
      {:ok, {:late_hold, cancelled}}
    end
  end

  defp move(
         order,
         %Payment{status: :pending} = payment,
         "waiting_for_capture",
         _amount,
         open_after_payment
       ) do
    with {:ok, _payment} <- Payments.advance(Repo, order, payment, :authorized, :system),
         {:ok, _order} <- open_after_payment.(Repo, order) do
      {:ok, :authorized}
    end
  end

  defp move(
         %Order{status: :cancelled} = order,
         %Payment{status: status} = payment,
         "succeeded",
         amount,
         _open_after_payment
       )
       when status in [:pending, :authorized, :cancelled, :paid] do
    with {:ok, payment} <- record_capture(order, payment, amount),
         {:ok, _refund} <- refund_cancelled(payment) do
      {:ok, :refunded_paid}
    end
  end

  defp move(
         %Order{checkout_platform: :android} = order,
         %Payment{status: :cancelled} = payment,
         "succeeded",
         amount,
         _open_after_payment
       ) do
    with {:ok, payment} <- record_capture(order, payment, amount),
         {:ok, _refund} <- refund_cancelled(payment) do
      {:ok, :refunded_paid}
    end
  end

  defp move(order, %Payment{status: status} = payment, "succeeded", amount, open_after_payment)
       when status in [:pending, :authorized] do
    with {:ok, payment} <- payment |> Ecto.Changeset.change(amount: amount) |> Repo.update(),
         {:ok, _payment} <-
           Payments.advance(Repo, order, payment, :paid, :system, %{
             paid_at: DateTime.utc_now(:second),
             fiscalized_by: if(order.crm, do: :crm)
           }),
         {:ok, _order} <- open_after_payment.(Repo, order) do
      {:ok, :paid}
    end
  end

  defp move(order, %Payment{status: status} = payment, "canceled", _amount, _open_after_payment)
       when status in [:pending, :authorized] do
    with {:ok, _payment} <- Payments.advance(Repo, order, payment, :cancelled, :system) do
      result =
        cond do
          order.awaiting_payment and payment.details["saved_payment_method_id"] ->
            :saved_method_canceled

          order.awaiting_payment and order.checkout_platform == :android ->
            :attempt_declined

          order.awaiting_payment ->
            :abandoned

          true ->
            :cancelled
        end

      {:ok, result}
    end
  end

  defp move(
         _order,
         %Payment{status: status} = payment,
         "waiting_for_capture",
         _amount,
         _open_after_payment
       )
       when status in [:cancelled, :failed],
       do: {:ok, {:late_hold, payment}}

  defp move(_order, _payment, _status, _amount, _open_after_payment), do: {:ok, :unchanged}

  defp record_capture(_order, %Payment{status: :paid} = payment, amount) do
    if payment.amount == amount,
      do: {:ok, payment},
      else: {:error, :amount_mismatch}
  end

  defp record_capture(order, payment, amount) do
    case payment |> Ecto.Changeset.change(amount: amount) |> Repo.update() do
      {:ok, payment} ->
        Payments.advance(Repo, order, payment, :paid, :system, %{
          paid_at: DateTime.utc_now(:second),
          fiscalized_by: if(order.crm, do: :crm)
        })

      error ->
        error
    end
  end

  defp refund_cancelled(payment) do
    case Payments.refund_left(payment) do
      left when left > 0 -> Payments.refund(payment, left, %{reason: "order cancelled"})
      _ -> {:ok, nil}
    end
  end

  defp publish(order, :abandoned), do: Online.abandon(Repo.get!(Order, order.id))

  defp publish(order, :cancelled) do
    order = Repo.get!(Order, order.id)
    if Oms.active_order?(order), do: Online.abandon(order), else: :ok
  end

  defp publish(%Order{awaiting_payment: true} = order, changed)
       when changed in [:authorized, :paid] do
    Oms.payment_confirmed(order, changed)
  end

  defp publish(_order, {:late_hold, payment}), do: Online.release(payment)

  defp publish(_order, _changed), do: :ok

  defp check_amount(payment, remote) do
    expected =
      if remote["status"] == "succeeded",
        do: payment.amount,
        else: get_in(payment.details, ["hold_amount"]) || payment.amount

    case Api.parse_amount(remote["amount"]) do
      {:ok, amount} when amount > 0 ->
        if remote["status"] == "succeeded" do
          if amount != expected,
            do:
              Logger.warning(
                "yookassa payment #{payment.external_id} captured #{amount}, expected #{expected}"
              )

          {:ok, amount}
        else
          if amount == expected, do: {:ok, amount}, else: {:error, :amount_mismatch}
        end

      other ->
        Logger.error(
          "yookassa payment #{payment.external_id} has amount #{inspect(other)}, expected #{expected}"
        )

        {:error, :amount_mismatch}
    end
  end

  defp locked(external_id) do
    Repo.one(
      from(p in Payment,
        where: p.provider == "yookassa" and p.external_id == ^external_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp locked_order(order_id) do
    Repo.one(from(o in Order, where: o.id == ^order_id, lock: "FOR UPDATE"))
  end

  defp check_payment_recipient(%Payment{details: %{"shop_id" => shop_id}}, remote),
    do: Response.check_create_recipient(remote, %{"shop_id" => shop_id}, shop_id)

  defp check_payment_recipient(_payment, _remote), do: :ok

  defp maybe_save_method(
         %Payment{
           details: %{
             "save_payment_method" => true,
             "client_id" => client_id,
             "shop_id" => shop_id,
             "consented_at" => consented_at
           }
         },
         remote
       ) do
    with %{"account_id" => ^shop_id} <- remote["recipient"],
         %{"saved" => true} = method <- remote["payment_method"] do
      SavedMethods.save_from_provider(client_id, shop_id, method, consented_at)
    else
      _ -> :ok
    end
  end

  defp maybe_save_method(_payment, _remote), do: :ok
end

defmodule Delivest.Payments.Online.Capture do
  import Ecto.Query
  require Logger

  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.Yookassa.Api
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Online, Payment}
  alias Delivest.Payments.Online.Response
  alias Delivest.Repo

  @release_lease_ms 185_000

  def capture(%Order{} = order, %Payment{status: :authorized, external_id: id} = payment)
      when is_binary(id) do
    with {:ok, remote} <-
           request_capture(Yookassa.get_settings(), capture_key(payment), id, payment.amount) do
      confirm_capture(order, id, remote)
    end
  end

  def capture(_order, _payment), do: :ok

  def capture_key(payment), do: key(payment, "capture")

  def request_capture(settings, key, id, amount) do
    case Api.capture(settings, key, id, amount) do
      {:ok, _remote} = result ->
        result

      {:error, reason} ->
        case Api.get_payment(settings, id) do
          {:ok, %{"id" => ^id, "status" => "succeeded"}} = result -> result
          _ -> {:error, reason}
        end
    end
  end

  def confirm_capture(order, id, %{"id" => id, "status" => "succeeded"} = remote) do
    with {:ok, _changed} <- Online.apply_remote(remote) do
      Logger.info("yookassa payment #{id} of order #{order.number} was captured")
      :ok
    end
  end

  def confirm_capture(_order, _id, _remote), do: {:error, :capture_not_confirmed}

  # The intent lives on the payment, which is already locked in the order ->
  # payment order used by confirmation and refunds. It survives worker death.
  def prepare_release(event, %Payment{id: payment_id} = snapshot) do
    order = lock_order(snapshot.order_id)
    payment = lock_payment(payment_id)
    settings = Yookassa.get_settings()
    intent = payment.details["release_intent"]
    now = DateTime.utc_now()

    cond do
      payment.details["released"] == true or not is_binary(payment.external_id) ->
        :continue

      payment.order_id != order.id or payment.provider != "yookassa" or
        payment.status not in [:authorized, :cancelled, :failed] or
          (not is_nil(event) and
             (event.aggregate_id != order.id or order.status != :cancelled or
                not is_nil(order.deleted_at) or payment.status != :cancelled)) ->
        {:retry, :release_request_conflict}

      Response.verify_shop(settings, payment) != :ok ->
        {:retry, :shop_mismatch}

      intent && intent["lease_until"] &&
          lease_active?(intent["lease_until"], now) ->
        :busy

      intent &&
          (intent["external_id"] != payment.external_id or
             intent["amount"] != payment.amount or intent["shop_id"] != settings.shop_id or
             intent["order_id"] != order.id or
             intent["hold_amount"] != (payment.details["hold_amount"] || payment.amount) or
             intent["idempotency_key"] != key(payment, "cancel")) ->
        {:retry, :release_request_conflict}

      true ->
        claim =
          (intent ||
             %{
               "idempotency_key" => key(payment, "cancel"),
               "external_id" => payment.external_id,
               "amount" => payment.amount,
               "hold_amount" => payment.details["hold_amount"] || payment.amount,
               "shop_id" => settings.shop_id,
               "order_id" => order.id
             })
          |> Map.put("event_id", event && event.id)
          |> Map.put("token", Ecto.UUID.generate())
          |> Map.put(
            "lease_until",
            DateTime.to_iso8601(DateTime.add(now, @release_lease_ms, :millisecond))
          )
          |> Map.put("payment_id", payment.id)

        payment
        |> Payment.link_changeset(payment.external_id, %{"release_intent" => claim})
        |> Repo.update!()

        {:release, claim, settings}
    end
  end

  def request_release(claim, settings) do
    id = claim["external_id"]

    with {:ok, remote} <- Api.get_payment(settings, id),
         {:ok, remote} <- Response.normalize_payment(remote, id),
         :ok <- verify_release_remote(remote, claim) do
      case remote["status"] do
        "waiting_for_capture" ->
          case Api.cancel(settings, claim["idempotency_key"], id) do
            {:ok, cancelled} ->
              validate_release_result(cancelled, claim)

            {:error, reason} ->
              case Api.get_payment(settings, id) do
                {:ok, recovered} ->
                  case validate_release_result(recovered, claim) do
                    {:ok, %{"status" => "waiting_for_capture"}} -> {:error, reason}
                    result -> result
                  end

                _ ->
                  {:error, reason}
              end
          end

        _ ->
          {:ok, remote}
      end
    end
  end

  def finish_release(event, claim, result) do
    order = lock_order(claim["order_id"])
    payment = lock_payment(claim["payment_id"])
    intent = payment.details["release_intent"]
    settings = Yookassa.get_settings()

    cond do
      is_nil(intent) or intent["token"] != claim["token"] or
          (not is_nil(event) and claim["event_id"] != event.id) ->
        :busy

      payment.order_id != order.id or payment.provider != "yookassa" or
        payment.external_id != claim["external_id"] or payment.amount != claim["amount"] or
          key(payment, "cancel") != claim["idempotency_key"] ->
        {:retry, :release_request_conflict}

      (not is_nil(event) and
         (event.aggregate_id != order.id or order.status != :cancelled or
            not is_nil(order.deleted_at) or payment.status not in [:paid, :cancelled])) or
        settings.shop_id != claim["shop_id"] or
        Response.verify_shop(settings, payment) != :ok or
          (payment.details["hold_amount"] || payment.amount) != claim["hold_amount"] ->
        {:retry, :release_request_conflict}

      true ->
        case result do
          {:ok, %{"status" => "canceled"}} ->
            if payment.status == :paid do
              update_release_details(payment, intent, false)
              :continue
            else
              update_release_details(payment, intent, true)
              :continue
            end

          {:ok, %{"status" => "succeeded"} = remote} ->
            case Online.apply_remote(remote) do
              {:ok, _changed} ->
                update_release_details(lock_payment(payment.id), intent, false)
                :continue

              {:error, reason} ->
                {:retry, reason}
            end

          {:ok, %{"status" => "pending"}} ->
            update_release_details(
              payment,
              Map.put(intent, "pending_event_id", claim["event_id"]),
              false
            )

            :continue

          {:error, reason} ->
            update_release_details(payment, intent, false)
            {:retry, reason}

          _ ->
            update_release_details(payment, intent, false)
            {:retry, :release_not_confirmed}
        end
    end
  end

  def release(%Payment{external_id: id, details: details} = payment) when is_binary(id) do
    if details["released"] do
      :ok
    else
      with {:ok, prepared} <-
             Repo.transaction(fn ->
               prepare_release(nil, payment)
             end) do
        case prepared do
          {:release, claim, settings} ->
            result = request_release(claim, settings)

            case Repo.transaction(fn ->
                   finish_release(nil, claim, result)
                 end) do
              {:ok, status} when status in [:continue, :ok] -> :ok
              {:ok, {:retry, reason}} -> {:error, reason}
              {:ok, :busy} -> {:error, :release_busy}
              error -> error
            end

          :continue ->
            :ok

          :busy ->
            {:error, :release_busy}

          {:retry, reason} ->
            {:error, reason}
        end
      end
    end
  end

  def release(_payment), do: :ok

  defp validate_release_result(remote, claim) do
    with {:ok, remote} <- Response.normalize_payment(remote, claim["external_id"]),
         :ok <- verify_release_remote(remote, claim),
         true <- remote["status"] != "pending" or {:error, :release_not_confirmed} do
      {:ok, remote}
    end
  end

  defp verify_release_remote(remote, claim) do
    cond do
      remote["amount"] && remote["status"] != "succeeded" &&
          Api.parse_amount(remote["amount"]) != {:ok, claim["hold_amount"]} ->
        {:error, :amount_mismatch}

      Response.check_recipient(remote, claim["shop_id"]) != :ok ->
        {:error, :shop_mismatch}

      true ->
        :ok
    end
  end

  defp update_release_details(payment, intent, released?) do
    details =
      payment.details
      |> Map.put("release_intent", %{intent | "token" => nil, "lease_until" => nil})
      |> then(fn details ->
        if released?, do: Map.put(details, "released", true), else: details
      end)

    payment |> Ecto.Changeset.change(details: details) |> Repo.update!()
  end

  defp lease_active?(value, now) do
    case DateTime.from_iso8601(value) do
      {:ok, until, _offset} -> DateTime.after?(until, now)
      _ -> false
    end
  end

  defp lock_order(id), do: Repo.one!(from(o in Order, where: o.id == ^id, lock: "FOR UPDATE"))

  defp lock_payment(id),
    do: Repo.one!(from(p in Payment, where: p.id == ^id, lock: "FOR UPDATE"))

  defp key(%Payment{id: id}, action), do: id <> ":" <> action
end

defmodule Delivest.Payments.Online.Refunds do
  import Ecto.Query
  require Logger

  alias Delivest.Fiscal
  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.Yookassa.Api
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Payment, Refund}
  alias Delivest.Payments.Online.{Lookup, Response}
  alias Delivest.Repo

  def send_refund(%Refund{payment: %Payment{external_id: payment_id}} = refund)
      when is_binary(payment_id) do
    settings = Yookassa.get_settings()

    with :ok <- Response.verify_shop(settings, refund.payment),
         {:ok, remote} <- fetch_or_create_refund(refund, settings),
         {:ok, _refund} <- apply_refund(refund, remote) do
      :ok
    else
      error -> record_refund_error(refund, error)
    end
  end

  def send_refund(_refund), do: {:cancel, :no_payment}

  def sync_refund(external_id) when is_binary(external_id) do
    settings = Yookassa.get_settings()

    case Api.get_refund(settings, external_id) do
      {:ok, %{"id" => ^external_id} = remote} ->
        case Repo.get_by(Refund, provider: "yookassa", external_id: external_id) do
          %Refund{} = refund -> apply_refund(refund, remote)
          nil -> recover_refund(remote)
        end

      {:error, _} = error ->
        error

      _ ->
        {:error, :refund_id_mismatch}
    end
  end

  defp recover_refund(%{"metadata" => %{"refund_id" => id}, "id" => external_id}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Refund{status: :pending, external_id: nil} = refund <-
           Repo.get_by(Refund, provider: "yookassa", id: id) do
      reconcile_refund(Repo.preload(refund, :payment), external_id)
    else
      _ -> {:error, :refund_not_found}
    end
  end

  defp recover_refund(_), do: {:error, :refund_not_found}

  defp fetch_or_create_refund(%Refund{external_id: id}, settings) when is_binary(id),
    do: Api.get_refund(settings, id)

  defp fetch_or_create_refund(refund, settings) do
    # Reserve the one allowed POST before leaving the database. A worker
    # crash, timeout or lost response can only be followed by a GET.
    now = DateTime.utc_now(:second)
    cutoff = DateTime.add(now, -86_400)

    claim =
      from(r in Refund,
        where:
          r.id == ^refund.id and r.status == :pending and
            is_nil(r.external_id) and is_nil(r.provider_attempted_at) and r.inserted_at > ^cutoff
      )

    case Repo.update_all(claim, set: [provider_attempted_at: now]) do
      {1, _} ->
        Api.create_refund(settings, refund.id, %{
          payment_id: refund.payment.external_id,
          amount: Api.amount(refund.amount),
          description: refund.reason,
          metadata: %{refund_id: refund.id}
        })

      _ ->
        lookup_refund(refund, settings)
    end
  end

  def reconcile_refund(refund, expected_id \\ nil) do
    settings = Yookassa.get_settings()

    with :ok <- Response.verify_shop(settings, refund.payment),
         {:ok, remote} <- lookup_refund(refund, settings),
         true <-
           is_nil(expected_id) or remote["id"] == expected_id or {:error, :refund_id_mismatch},
         {:ok, _} = result <- apply_refund(refund, remote) do
      result
    else
      error -> record_refund_error(refund, error)
    end
  end

  defp lookup_refund(refund, settings) do
    case Lookup.unique(
           &Api.list_refunds(settings, &1),
           [payment_id: refund.payment.external_id],
           %{"refund_id" => refund.id}
         ) do
      {:error, :not_found} -> {:error, :refund_outcome_unknown}
      other -> other
    end
  end

  defp record_refund_error(refund, {:error, reason} = error) do
    signal = if is_atom(reason), do: Atom.to_string(reason), else: "refund_outcome_unknown"

    from(r in Refund,
      where: r.id == ^refund.id and r.status == :pending and is_nil(r.external_id)
    )
    |> Repo.update_all(set: [reconciliation_error: signal, updated_at: DateTime.utc_now(:second)])

    Logger.warning("YooKassa refund #{refund.id} needs verification: #{signal}")
    error
  end

  defp apply_refund(
         %Refund{} = refund,
         %{"id" => id, "status" => status} = remote
       )
       when is_binary(id) and status in ["pending", "succeeded", "canceled"] do
    Repo.transaction(fn ->
      _order = locked_order(refund.order_id) || Repo.rollback(:order_not_found)

      payment =
        Repo.one!(from(p in Payment, where: p.id == ^refund.payment_id, lock: "FOR UPDATE"))

      locked = Repo.one!(from(r in Refund, where: r.id == ^refund.id, lock: "FOR UPDATE"))

      with :ok <- check_refund_identity(locked, payment, remote),
           {:ok, changed} <- move_refund(locked, id, status) do
        changed
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp apply_refund(_refund, _remote), do: {:error, :bad_response}

  defp move_refund(%Refund{status: status} = refund, _id, _remote_status)
       when status != :pending,
       do: {:ok, refund}

  defp move_refund(refund, id, "succeeded") do
    with {:ok, refund} <-
           refund
           |> Refund.move_changeset(:succeeded, %{
             external_id: id,
             refunded_at: DateTime.utc_now(:second)
           })
           |> Ecto.Changeset.change(provider: "yookassa", reconciliation_error: nil)
           |> Repo.update(),
         :ok <- Fiscal.enqueue_online_refund(refund) do
      {:ok, refund}
    end
  end

  defp move_refund(refund, id, "canceled") do
    refund
    |> Refund.move_changeset(:failed, %{external_id: id})
    |> Ecto.Changeset.change(provider: "yookassa", reconciliation_error: nil)
    |> Repo.update()
  end

  defp move_refund(refund, id, "pending") do
    refund
    |> Ecto.Changeset.change(external_id: id, provider: "yookassa", reconciliation_error: nil)
    |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now(:second))
    |> Repo.update()
  end

  defp check_refund_identity(refund, payment, remote) do
    settings = Yookassa.get_settings()

    cond do
      payment.provider != "yookassa" or payment.order_id != refund.order_id or
          not is_binary(payment.external_id) ->
        {:error, :payment_mismatch}

      Response.verify_shop(settings, payment) != :ok or
          Response.check_recipient(remote, settings.shop_id) != :ok ->
        {:error, :shop_mismatch}

      match?(%{"refund_id" => id} when id != refund.id, remote["metadata"]) ->
        {:error, :refund_id_mismatch}

      refund.external_id && refund.external_id != remote["id"] ->
        {:error, :refund_id_mismatch}

      remote["payment_id"] != payment.external_id ->
        {:error, :payment_mismatch}

      Api.parse_amount(remote["amount"]) != {:ok, refund.amount} ->
        {:error, :amount_mismatch}

      true ->
        :ok
    end
  end

  defp locked_order(order_id) do
    Repo.one(from(o in Order, where: o.id == ^order_id, lock: "FOR UPDATE"))
  end
end

defmodule Delivest.Payments.Online.Start do
  import Ecto.Query
  alias Delivest.Oms
  alias Delivest.Identity.Branch
  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.Yookassa.Api
  alias Delivest.Oms.Order
  alias Delivest.Payments
  alias Delivest.Payments.{Online, Payment, SavedMethods}
  alias Delivest.Payments.Online.Response
  alias Delivest.Repo

  def start(%Order{awaiting_payment: true} = order) do
    with %Payment{} = payment <- pending(order.id) do
      case payment.details do
        %{"confirmation_url" => url} when is_binary(url) ->
          {:ok, url}

        _details when is_binary(payment.external_id) ->
          with {:ok, _changed} <- Online.sync(payment.external_id), do: {:ok, nil}

        _details ->
          create(order, payment)
      end
    else
      nil ->
        if SavedMethods.fallback_available?(order.id) or retry_available?(order),
          do: {:ok, nil},
          else: {:error, :no_payment}
    end
  end

  def start(%Order{}), do: {:error, :not_awaiting}

  def fallback(%Order{awaiting_payment: true, status: :created, client_id: client_id} = order)
      when not is_nil(client_id) do
    with true <- Yookassa.ready?() || {:error, :online_unavailable},
         {:ok, branch} <- Delivest.Identity.get_branch(order.branch_id),
         true <- :online in Payments.enabled_methods(branch) || {:error, :payment_method_disabled},
         %Payment{} = previous <- last_saved_payment(order.id),
         true <- previous.status == :cancelled || {:error, :payment_outcome_unknown},
         :ok <- verify_previous_attempt(previous),
         {:ok, payment} <- new_fallback_payment(order) do
      create(order, payment)
    else
      nil -> {:error, :fallback_unavailable}
      false -> {:error, :fallback_unavailable}
      error -> error
    end
  end

  def fallback(_order), do: {:error, :fallback_unavailable}

  def retry_available?(
        %Order{checkout_platform: :android, awaiting_payment: true, status: :created} = order
      ) do
    not is_nil(retryable_payment(order.id)) and is_nil(pending(order.id))
  end

  def retry_available?(_order), do: false

  def retry(%Order{checkout_platform: :android, client_id: client_id} = order)
      when not is_nil(client_id) do
    with true <- Yookassa.ready?() || {:error, :online_unavailable},
         {:ok, branch} <- Delivest.Identity.get_branch(order.branch_id),
         true <- :online in Payments.enabled_methods(branch) || {:error, :payment_method_disabled},
         %Payment{} = previous <- retryable_payment(order.id),
         :ok <- verify_previous_attempt(previous),
         {:ok, payment} <- new_retry_payment(order, previous.id) do
      create(order, payment)
    else
      nil -> {:error, :payment_retry_unavailable}
      error -> error
    end
  end

  def retry(_order), do: {:error, :payment_retry_unavailable}

  defp retryable_payment(order_id) do
    Repo.one(
      from p in Payment,
        where:
          p.order_id == ^order_id and p.method == :online and not is_nil(p.external_id) and
            p.status == :cancelled and
            fragment("(?->>'saved_payment_method_id') IS NULL", p.details),
        order_by: [desc: p.inserted_at, desc: p.id],
        limit: 1
    )
  end

  defp new_retry_payment(order, previous_id) do
    Repo.transaction(fn ->
      current = locked_order(order.id) || Repo.rollback(:not_awaiting)

      unless current.awaiting_payment and current.status == :created do
        Repo.rollback(:not_awaiting)
      end

      case pending(order.id) do
        %Payment{} = payment ->
          payment

        nil ->
          unless match?(%Payment{id: ^previous_id}, retryable_payment(order.id)) do
            Repo.rollback(:payment_outcome_unknown)
          end

          %Payment{
            order_id: current.id,
            branch_id: current.branch_id,
            method: :online,
            amount: current.total_amount,
            status: :pending,
            provider: "yookassa",
            details: %{"android_retry" => true}
          }
          |> Payment.changeset(%{})
          |> Repo.insert!()
      end
    end)
  end

  defp verify_previous_attempt(%Payment{
         external_id: nil,
         details: %{"no_remote_attempt" => true}
       }),
       do: :ok

  defp verify_previous_attempt(%Payment{external_id: id, details: details}) when is_binary(id) do
    case Api.get_payment(Yookassa.get_settings(), id) do
      {:ok, %{"status" => "canceled"} = remote} ->
        Response.check_create_recipient(remote, details, details["shop_id"])

      {:ok, _other} ->
        {:error, :payment_outcome_unknown}

      error ->
        error
    end
  end

  defp verify_previous_attempt(_payment), do: {:error, :payment_outcome_unknown}

  defp last_saved_payment(order_id) do
    Repo.one(
      from(p in Payment,
        where:
          p.order_id == ^order_id and
            fragment("(?->>'saved_payment_method_id') IS NOT NULL", p.details),
        order_by: [desc: p.inserted_at],
        limit: 1
      )
    )
  end

  defp new_fallback_payment(order) do
    Repo.transaction(fn ->
      current = locked_order(order.id) || Repo.rollback(:not_awaiting)

      if not (current.awaiting_payment and current.status == :created),
        do: Repo.rollback(:not_awaiting)

      if pending(order.id), do: Repo.rollback(:payment_outcome_unknown)
      if not SavedMethods.fallback_available?(order.id), do: Repo.rollback(:fallback_unavailable)

      %Payment{
        order_id: current.id,
        branch_id: current.branch_id,
        method: :online,
        amount: current.total_amount,
        status: :pending,
        provider: "yookassa",
        details: %{"saved_method_fallback" => true, "shop_id" => Yookassa.get_settings().shop_id}
      }
      |> Payment.changeset(%{})
      |> Repo.insert!()
    end)
  end

  defp create(order, payment) do
    if Yookassa.ready?(), do: create_enabled(order, payment), else: {:error, :online_unavailable}
  end

  defp create_enabled(order, payment) do
    settings = Yookassa.get_settings()

    with :ok <- same_shop?(settings, payment.details),
         {:ok, attempt} <- mark_provider_attempt(order, payment, settings) do
      case attempt do
        {:previous, current} ->
          with {:ok, _} <- Online.reconcile_payment(current) do
            {:ok, Repo.reload!(current).details["confirmation_url"]}
          end

        _ ->
          create_attempt(order, payment, settings, attempt)
      end
    end
  end

  defp mark_provider_attempt(order, payment, settings) do
    Repo.transaction(fn ->
      current = locked_order(order.id) || Repo.rollback(:not_awaiting)

      if not (current.awaiting_payment and current.status == :created),
        do: Repo.rollback(:not_awaiting)

      locked = Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))

      if locked.status != :pending or pending(order.id).id != locked.id,
        do: Repo.rollback(:payment_outcome_unknown)

      cond do
        locked.external_id ->
          :existing

        locked.details["provider_attempted_at"] ->
          {:previous, locked}

        true ->
          locked
          |> Ecto.Changeset.change(
            details:
              (locked.details || %{})
              |> Map.put(
                "provider_attempted_at",
                DateTime.utc_now(:second) |> DateTime.to_iso8601()
              )
              |> Map.put("provider_shop_id", settings.shop_id)
              |> Map.put("attempt_generation", 1)
          )
          |> Repo.update!()

          {:fresh, 1}
      end
    end)
  end

  defp create_attempt(order, payment, settings, attempt) do
    case Repo.transaction(fn ->
           current = locked_order(order.id) || Repo.rollback(:not_awaiting)

           if not (current.awaiting_payment and current.status == :created),
             do: Repo.rollback(:not_awaiting)

           locked_payment =
             Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))

           if locked_payment.status != :pending or pending(order.id).id != locked_payment.id,
             do: Repo.rollback(:payment_outcome_unknown)

           context = locked_payment.details || %{}

           if locked_payment.external_id do
             {:existing, locked_payment}
           else
             with :ok <- same_shop?(settings, context),
                  :ok <- saved_method_gate(context),
                  :ok <- retry_window(locked_payment, context, order.checkout_platform),
                  {:ok, provider_method_id} <- provider_method(order, context) do
               {:ready, locked_payment, context, provider_method_id}
             else
               {:error, :saved_payment_method_not_found} ->
                 if attempt == {:fresh, 1} and context["attempt_generation"] == 1 do
                   locked_payment
                   |> Ecto.Changeset.change(
                     status: :cancelled,
                     details: Map.put(context, "no_remote_attempt", true)
                   )
                   |> Repo.update!()

                   {:no_remote_attempt}
                 else
                   Repo.rollback(:payment_outcome_unknown)
                 end

               {:error, reason} ->
                 Repo.rollback(reason)
             end
           end
         end) do
      {:ok, {:existing, existing}} ->
        {:ok, existing.details["confirmation_url"]}

      {:ok, {:rejected, reason}} ->
        {:error, reason}

      {:ok, {:no_remote_attempt}} ->
        {:ok, nil}

      {:ok, {:ready, locked_payment, context, provider_method_id}} ->
        create_with_method(order, payment, settings, locked_payment, context, provider_method_id)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp create_with_method(order, payment, settings, locked_payment, context, provider_method_id) do
    result =
      Api.create_payment(
        settings,
        payment.id,
        body(order, locked_payment, context, provider_method_id)
      )

    with {:ok, remote} <- result,
         {:ok, id, url} <- Response.confirmation(remote),
         :ok <- Response.check_create_recipient(remote, context, settings.shop_id),
         {:ok, _payment} <- bind_created_payment(payment, context, id, url),
         {:ok, _changed} <- apply_created_remote(remote) do
      {:ok, url}
    else
      {:error, {:http_error, code, _} = reason}
      when code in 400..499 and code not in [408, 409] ->
        case clear_rejected_attempt(payment, context) do
          :ok -> {:error, reason}
          _ -> {:error, :payment_outcome_unknown}
        end

      _ ->
        {:error, :payment_outcome_unknown}
    end
  end

  defp bind_created_payment(payment, context, id, url) do
    Repo.transaction(fn ->
      locked_order(payment.order_id) || Repo.rollback(:payment_not_found)
      current = Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))

      unless current.external_id in [nil, id] and
               current.details["provider_attempted_at"] == context["provider_attempted_at"] do
        Repo.rollback(:payment_outcome_unknown)
      end

      # A webhook may have set the status before this response was stored.
      # Keep that status and attach the URL to the same provider object.
      current
      |> Payment.link_changeset(id, %{"confirmation_url" => url, "hold_amount" => current.amount})
      |> Repo.update!()
    end)
  end

  defp clear_rejected_attempt(payment, context) do
    Repo.transaction(fn ->
      locked_order(payment.order_id) || Repo.rollback(:payment_not_found)
      current = Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))

      if current.status == :pending and is_nil(current.external_id) and
           current.details["provider_attempted_at"] == context["provider_attempted_at"] do
        current
        |> Ecto.Changeset.change(
          details:
            Map.drop(current.details, [
              "provider_attempted_at",
              "attempt_generation",
              "provider_shop_id"
            ])
        )
        |> Repo.update!()
      else
        Repo.rollback(:payment_outcome_unknown)
      end
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp body(order, payment, context, provider_method_id) do
    base = %{
      amount: Api.amount(payment.amount),
      capture: false,
      confirmation: %{type: "redirect", return_url: return_url(order)},
      description: "Заказ #{Oms.order_short_number(order)}",
      metadata: %{order_id: order.id, payment_id: payment.id}
    }

    cond do
      provider_method_id ->
        Map.put(base, :payment_method_id, provider_method_id)

      context["save_payment_method"] ->
        Map.put(base, :save_payment_method, true)

      true ->
        base
    end
  end

  defp same_shop?(settings, %{"shop_id" => shop_id}) do
    if settings.shop_id == shop_id, do: :ok, else: {:error, :saved_payment_shop_changed}
  end

  defp same_shop?(_settings, _context), do: :ok

  defp saved_method_gate(%{"save_payment_method" => true}) do
    if SavedMethods.enabled?(), do: :ok, else: {:error, :saved_payment_methods_disabled}
  end

  defp saved_method_gate(%{"saved_payment_method_id" => _id}) do
    if SavedMethods.enabled?(), do: :ok, else: {:error, :saved_payment_methods_disabled}
  end

  defp saved_method_gate(_context), do: :ok

  defp provider_method(_order, %{
         "saved_payment_method_id" => id,
         "client_id" => client_id,
         "shop_id" => shop_id
       }) do
    case SavedMethods.active(client_id, shop_id, id, "FOR UPDATE") do
      nil -> {:error, :saved_payment_method_not_found}
      method -> {:ok, method.provider_method_id}
    end
  end

  defp provider_method(_order, _context), do: {:ok, nil}

  defp retry_window(payment, context, platform) do
    if platform == :android or context["save_payment_method"] == true or
         not is_nil(context["saved_payment_method_id"]) or
         context["saved_method_fallback"] == true do
      if DateTime.diff(DateTime.utc_now(), payment.inserted_at, :second) < 82_800,
        do: :ok,
        else: {:error, :payment_outcome_unknown}
    else
      :ok
    end
  end

  defp apply_created_remote(remote) do
    case Api.parse_amount(remote["amount"]) do
      {:ok, _amount} -> Online.apply_remote(remote)
      :error -> {:ok, :unchanged}
    end
  end

  defp return_url(order) do
    slug = Repo.one(from(b in Branch, where: b.id == ^order.branch_id, select: b.slug))

    case order.mobile_app_id && Repo.get(Delivest.Mobile.Application, order.mobile_app_id) do
      %Delivest.Mobile.Application{active: true} = app ->
        "https://#{app.links_domain}/mobile/orders/#{slug}/#{order.id}"

      _ ->
        Delivest.PublicSite.primary_url() <> "/#{slug}?order=" <> order.id
    end
  end

  defp pending(order_id) do
    Repo.one(
      from(p in Payment,
        where: p.order_id == ^order_id and p.method == :online and p.status == :pending,
        order_by: [desc: p.inserted_at],
        limit: 1
      )
    )
  end

  defp locked_order(order_id) do
    Repo.one(from(o in Order, where: o.id == ^order_id, lock: "FOR UPDATE"))
  end
end

defmodule Delivest.Payments.Online.Recovery do
  import Ecto.Query
  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.Yookassa.Api
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Online, Payment}
  alias Delivest.Payments.Online.{Lookup, Response}
  alias Delivest.Repo

  def sync(external_id) when is_binary(external_id) do
    case Api.get_payment(Yookassa.get_settings(), external_id) do
      {:ok, remote} ->
        with {:ok, remote} <- Response.normalize_payment(remote, external_id) do
          case Online.apply_remote(remote) do
            {:error, :payment_not_found} -> recover_payment(remote)
            result -> result
          end
        end

      {:error, _} = error ->
        error
    end
  end

  defp recover_payment(%{"metadata" => %{"payment_id" => id, "order_id" => order_id}} = remote) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Payment{order_id: ^order_id, provider: "yookassa", external_id: nil} = payment <-
           Repo.get(Payment, id),
         true <- is_binary(payment.details["provider_attempted_at"]) do
      bind_payment(payment, remote, Yookassa.get_settings())
    else
      _ -> {:error, :payment_not_found}
    end
  end

  defp recover_payment(_remote), do: {:error, :payment_not_found}

  def reconcile_payment(payment) do
    settings = Yookassa.get_settings()
    metadata = %{"payment_id" => payment.id, "order_id" => payment.order_id}

    params = [
      "created_at.gte": DateTime.to_iso8601(DateTime.add(payment.inserted_at, -60)),
      limit: 100
    ]

    with :ok <- Response.verify_shop(settings, payment),
         {:ok, remote} <- Lookup.unique(&Api.list_payments(settings, &1), params, metadata) do
      bind_payment(payment, remote, settings)
    else
      _ -> {:error, :payment_outcome_unknown}
    end
  end

  defp bind_payment(payment, remote, settings) do
    with {:ok, id, url} <- Response.confirmation(remote),
         true <- remote["status"] in ["pending", "waiting_for_capture", "succeeded", "canceled"],
         {:ok, _} <-
           Repo.transaction(fn ->
             locked_order(payment.order_id) || Repo.rollback(:payment_not_found)

             current =
               Repo.one!(from(p in Payment, where: p.id == ^payment.id, lock: "FOR UPDATE"))

             unless current.external_id in [nil, id] and current.status in [:pending, :cancelled] and
                      current.details["provider_attempted_at"] ==
                        payment.details["provider_attempted_at"] and
                      Response.verify_shop(settings, current) == :ok and
                      Api.parse_amount(remote["amount"]) == {:ok, current.amount} and
                      Response.check_create_recipient(remote, current.details, settings.shop_id) ==
                        :ok do
               Repo.rollback(:payment_outcome_unknown)
             end

             current
             |> Payment.link_changeset(id, %{
               "confirmation_url" => url,
               "hold_amount" => current.amount
             })
             |> Repo.update!()
           end) do
      Online.apply_remote(remote)
    else
      _ -> {:error, :payment_outcome_unknown}
    end
  end

  defp locked_order(order_id) do
    Repo.one(from(o in Order, where: o.id == ^order_id, lock: "FOR UPDATE"))
  end
end
