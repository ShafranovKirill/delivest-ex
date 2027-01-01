defmodule Delivest.Oms.Orders.DeliveryFacts do
  @moduledoc "Order writes for explicit delivery promises and actual delivery facts."

  alias Delivest.Oms.Order

  def promise(repo, %Order{} = order, promised_at, initial?) do
    attrs = %{promised_delivery_at: promised_at}

    attrs =
      if initial?,
        do: Map.put(attrs, :initial_promised_delivery_at, promised_at),
        else: attrs

    order |> Ecto.Changeset.change(attrs) |> repo.update()
  end

  def actual(repo, %Order{delivered_at: nil} = order, occurred_at, received_at, source) do
    order
    |> Ecto.Changeset.change(%{
      delivered_at: occurred_at,
      delivery_actual_received_at: received_at,
      delivery_actual_source: source
    })
    |> repo.update()
  end

  def actual(_repo, %Order{} = order, _occurred_at, _received_at, _source),
    do: {:ok, order}
end
