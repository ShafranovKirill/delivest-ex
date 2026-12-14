defmodule Delivest.Repo.Migrations.CaptureMobileCampaignOpens do
  use Ecto.Migration

  def change do
    create table(:mobile_campaign_opens, primary_key: false) do
      add :notification_id,
          references(:customer_notifications, type: :binary_id, on_delete: :delete_all),
          primary_key: true

      add :client_id, references(:clients, type: :binary_id), null: false
      add :branch_id, references(:branches, type: :binary_id), null: false
      add :opened_at, :utc_datetime_usec, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end

    create index(:mobile_campaign_opens, [:client_id, :branch_id, :opened_at])

    alter table(:orders) do
      add :mobile_campaign_notification_id, :binary_id
    end
  end
end
