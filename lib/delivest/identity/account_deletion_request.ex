defmodule Delivest.Identity.AccountDeletionRequest do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "account_deletion_requests" do
    belongs_to :client, Delivest.Identity.Client
    field :submitted_at, :utc_datetime
  end
end
