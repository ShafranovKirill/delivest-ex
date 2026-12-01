defmodule Delivest.Mobile.OrderPushDelivery do
  use Ecto.Schema

  @primary_key {:event_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "mobile_order_push_deliveries" do
    belongs_to :order, Delivest.Oms.Order
    field :status, :string, default: "queued"
    timestamps(type: :utc_datetime)
  end
end
