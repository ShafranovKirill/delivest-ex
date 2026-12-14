defmodule Delivest.Mobile.Session do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "mobile_sessions" do
    belongs_to :app, Delivest.Mobile.Application, references: :app_id
    belongs_to :client, Delivest.Identity.Client
    field :installation_id, :binary_id
    field :refresh_hash, :binary, redact: true
    field :previous_hash, :binary, redact: true
    field :rotation_id, :binary_id
    field :rotated_at, :utc_datetime
    field :expires_at, :utc_datetime
    field :revoked_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end
end
