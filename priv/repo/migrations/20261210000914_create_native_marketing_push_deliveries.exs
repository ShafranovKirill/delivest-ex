defmodule Delivest.Repo.Migrations.CreateNativeMarketingPushDeliveries do
  use Ecto.Migration

  def change do
    create table(:customer_notification_native_deliveries, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :intent_id,
          references(:customer_notification_intents, type: :binary_id, on_delete: :delete_all),
          null: false

      add :session_id, :binary_id, null: false
      add :job_id, :bigint
      add :status, :string, null: false, default: "queued"
      add :last_error, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:customer_notification_native_deliveries, [:intent_id, :session_id])
    create index(:customer_notification_native_deliveries, [:status, :updated_at])
  end
end
