defmodule Delivest.Mobile.Device do
  use Ecto.Schema

  @primary_key false
  @foreign_key_type :binary_id
  schema "mobile_push_devices" do
    belongs_to :session, Delivest.Mobile.Session, primary_key: true
    field :project_id, :string
    field :push_token, :string, redact: true
    field :token_hash, :binary, redact: true
    field :allowed, :boolean
    timestamps(type: :utc_datetime)
  end
end
