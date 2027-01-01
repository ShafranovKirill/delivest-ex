defmodule Delivest.Couriers.DeliveryEvidence do
  @moduledoc "Locked delivery evidence used by order measurement transactions."

  import Ecto.Query

  alias Delivest.Couriers.Delivery

  def staff_handover(repo, order_id, courier_id) do
    repo.one(
      from(d in Delivery,
        where:
          d.order_id == ^order_id and d.provider == :staff and d.status == :picked_up and
            d.courier_id == ^courier_id,
        lock: "FOR UPDATE"
      )
    )
  end

  def provider_actual?(repo, order_id) do
    repo.exists?(
      from(d in Delivery,
        where:
          d.order_id == ^order_id and d.provider == :yandex and not is_nil(d.external_id) and
            (d.status == :delivered or
               (d.status == :picked_up and
                  fragment("?->>'status' = 'delivered_finish'", d.details)))
      )
    )
  end
end
