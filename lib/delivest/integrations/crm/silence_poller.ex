defmodule Delivest.Integrations.Crm.SilencePoller do
  @behaviour Delivest.Integrations.Poller

  import Ecto.Query

  alias Delivest.Oms
  alias Delivest.Oms.Order
  alias Delivest.Repo

  @impl true
  def key, do: :crm_silence

  @impl true
  def interval, do: 600

  @impl true
  def targets do
    Repo.all(
      from(o in Order,
        where: is_nil(o.deleted_at),
        where: fragment("?->>'provider' = 'frontpad'", o.crm),
        where: fragment("coalesce(?->>'alert', '') <> ''", o.crm),
        distinct: true,
        select: o.branch_id
      )
    )
  end

  @impl true
  def poll(branch_id), do: poll(branch_id, DateTime.utc_now())

  # Retire warnings already persisted by older versions, including final orders.
  # Accepted orders no longer need a subsequent CRM status to stay open.
  def poll(branch_id, _now) do
    from(o in Order,
      where: o.branch_id == ^branch_id and is_nil(o.deleted_at),
      where: fragment("?->>'provider' = 'frontpad'", o.crm),
      where: fragment("coalesce(?->>'alert', '') <> ''", o.crm)
    )
    |> Repo.all()
    |> Enum.filter(&legacy_alert?/1)
    |> Enum.each(&clear_legacy_alert/1)

    :done
  end

  # Match only this retired warning in either persisted locale. Other errors
  # still need reconciliation and must remain visible.
  def legacy_alert?(%Order{number: number, crm: %{provider: "frontpad", alert: alert}}) do
    alert in [
      "Frontpad has not changed the status of order #{number} for a long time. Check the order in Frontpad",
      "Frontpad давно не менял статус заказа #{number}. Проверьте заказ во Frontpad"
    ]
  end

  def legacy_alert?(_order), do: false

  defp clear_legacy_alert(order) do
    Oms.advance_order(order, order.status, :system,
      with: &Order.crm_changeset(&1, %{alert: nil}),
      precondition: fn _repo, locked ->
        if locked.status == order.status and legacy_alert?(locked),
          do: {:ok, :ready},
          else: {:error, :alert_changed}
      end
    )
  end
end
