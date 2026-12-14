defmodule Delivest.Segments.OrderMetrics do
  @moduledoc false

  import Ecto.Query

  def by_client(orders) do
    from o in orders,
      where: is_nil(o.deleted_at),
      group_by: o.client_id,
      select: %{
        client_id: o.client_id,
        order_count: fragment("COUNT(?) FILTER (WHERE ? = 'completed')", o.id, o.status),
        total_spent:
          fragment(
            "COALESCE(SUM(GREATEST(0, ? - COALESCE((SELECT SUM(r.amount) FROM order_refunds r WHERE r.order_id = ? AND r.status = 'succeeded'), 0))) FILTER (WHERE ? = 'completed'), 0)",
            o.total_amount,
            o.id,
            o.status
          ),
        last_order_at: fragment("MAX(?) FILTER (WHERE ? = 'completed')", o.inserted_at, o.status)
      }
  end

  def money_integer(%Decimal{} = value), do: Decimal.to_integer(value)
  def money_integer(value) when is_integer(value), do: value
end
