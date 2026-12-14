defmodule Delivest.Repo.Migrations.CreateMobilePushDevices do
  use Ecto.Migration

  def change do
    create table(:mobile_push_devices, primary_key: false) do
      add :session_id, references(:mobile_sessions, type: :binary_id), primary_key: true
      add :project_id, :string, null: false
      add :push_token, :text, null: false
      add :token_hash, :binary, null: false
      add :allowed, :boolean, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:mobile_push_devices, [:project_id, :token_hash])

    create table(:mobile_order_push_deliveries, primary_key: false) do
      add :event_id, :binary_id, primary_key: true
      add :order_id, references(:orders, type: :binary_id), null: false
      add :status, :string, null: false, default: "queued"
      timestamps(type: :utc_datetime)
    end
  end
end
