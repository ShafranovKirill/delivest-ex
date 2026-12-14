defmodule Delivest.Mobile.CampaignOpen do
  use Ecto.Schema

  @primary_key {:notification_id, :binary_id, autogenerate: false}
  schema "mobile_campaign_opens" do
    field :client_id, :binary_id
    field :branch_id, :binary_id
    field :opened_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
  end
end
