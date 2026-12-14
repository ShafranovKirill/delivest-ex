defmodule Delivest.Repo.Migrations.LeaseOrderPushSubscriptions do
  use Ecto.Migration

  def change do
    alter table(:push_subscriptions) do
      add :push_lease_token, :binary_id
      add :push_lease_until, :utc_datetime_usec
    end
  end
end
