defmodule Delivest.Payments.Online.PollWorker do
  use Oban.Worker, queue: :polling, max_attempts: 1

  import Ecto.Query

  require Logger

  alias Delivest.Integrations.Yookassa
  alias Delivest.Oms.Order
  alias Delivest.Payments.{Online, Payment, Refund}
  alias Delivest.Repo

  @quiet_seconds 120
  @limit 100
  @abandon_minutes 15

  @impl Oban.Worker
  def perform(_job) do
    if Yookassa.configured?() do
      now = DateTime.utc_now()
      poll(now)
      poll_refunds(now)
      abandon(now)
    end

    :ok
  end

  def poll_refunds(now) do
    cutoff = DateTime.add(now, -@quiet_seconds, :second)

    unbound =
      from(r in Refund,
        as: :refund,
        where: r.provider == "yookassa" and r.status == :pending and is_nil(r.external_id),
        where: r.updated_at < ^cutoff,
        where:
          not exists(
            from(j in Oban.Job,
              where: j.worker == "Delivest.Payments.Online.RefundWorker",
              where: j.state in ["available", "scheduled", "executing", "retryable"],
              where: fragment("?->>'refund_id' = ?::text", j.args, parent_as(:refund).id)
            )
          ),
        preload: :payment,
        order_by: r.updated_at,
        limit: @limit
      )
      |> Repo.all()
      |> Enum.map(fn refund -> {refund.id, Online.reconcile_refund(refund)} end)

    from(r in Refund,
      where: r.provider == "yookassa" and r.status == :pending and not is_nil(r.external_id),
      where: r.updated_at < ^cutoff,
      order_by: r.updated_at,
      limit: @limit,
      select: r.external_id
    )
    |> Repo.all()
    |> Enum.map(fn id -> {id, Online.sync_refund(id)} end)
    |> Enum.concat(unbound)
    |> tap(&log/1)
  end

  def poll(now) do
    cutoff = DateTime.add(now, -@quiet_seconds, :second)

    unbound =
      from(p in Payment,
        where:
          p.provider == "yookassa" and p.status in [:pending, :cancelled] and
            is_nil(p.external_id),
        where:
          not is_nil(p.details["provider_attempted_at"]) and
            is_nil(p.details["no_remote_attempt"]),
        where: p.updated_at < ^cutoff,
        order_by: p.updated_at,
        limit: @limit
      )
      |> Repo.all()
      |> Enum.map(fn payment ->
        result = Online.reconcile_payment(payment)

        if match?({:error, _}, result) do
          from(p in Payment, where: p.id == ^payment.id and is_nil(p.external_id))
          |> Repo.update_all(set: [updated_at: DateTime.utc_now(:second)])
        end

        {payment.id, result}
      end)

    from(p in Payment,
      where: p.provider == "yookassa" and p.status == :pending and not is_nil(p.external_id),
      where: p.updated_at < ^cutoff,
      order_by: p.updated_at,
      limit: @limit,
      select: p.external_id
    )
    |> Repo.all()
    |> Enum.map(fn id -> {id, Online.sync(id)} end)
    |> Enum.concat(unbound)
    |> tap(&log/1)
  end

  def abandon(now) do
    cutoff = DateTime.add(now, -@abandon_minutes, :minute)

    from(o in Order,
      join: p in Payment,
      on: p.order_id == o.id,
      where: o.awaiting_payment and o.status == :created and is_nil(o.deleted_at),
      where: p.method == :online and p.status == :pending and p.inserted_at < ^cutoff,
      where: not is_nil(p.external_id) or is_nil(p.details["provider_attempted_at"]),
      where:
        is_nil(o.checkout_platform) or o.checkout_platform != :android or is_nil(p.external_id),
      distinct: o.id,
      limit: @limit
    )
    |> Repo.all()
    |> Enum.map(fn order -> {order.id, Online.abandon(order)} end)
  end

  defp log(results) do
    for {id, {:error, reason}} <- results,
        do: Logger.warning("yookassa payment #{id} was not polled: #{inspect(reason)}")
  end
end
