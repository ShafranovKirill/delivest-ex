defmodule Delivest.Identity.Branch.FulfillmentSettings do
  use Ecto.Schema
  import Ecto.Changeset
  @primary_key false
  embedded_schema do
    field :delivery, :boolean, default: true
    field :pickup, :boolean, default: true
    field :dine_in, :boolean, default: true
    field :client_cancellation, :boolean, default: true
    field :preorder_enabled, :boolean, default: true
    field :preorder_when_closed, :boolean, default: true
    field :preorder_days, :integer, default: 2
  end

  @fields ~w(delivery pickup dine_in client_cancellation preorder_enabled preorder_when_closed preorder_days)a

  def changeset(settings, attrs) do
    settings
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_number(:preorder_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 30)
  end

  def enabled(settings \\ nil) do
    settings = settings || %__MODULE__{}
    Enum.filter([:delivery, :pickup, :dine_in], &(Map.get(settings, &1) == true))
  end
end
