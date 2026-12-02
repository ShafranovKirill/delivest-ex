defmodule Delivest.Repo.Migrations.CreateMobileSessions do
  use Ecto.Migration

  def change do
    create table(:mobile_sessions, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :app_id, references(:mobile_applications, column: :app_id, type: :binary_id),
        null: false

      add :client_id, references(:clients, type: :binary_id), null: false
      add :installation_id, :binary_id, null: false
      add :refresh_hash, :binary, null: false
      add :previous_hash, :binary
      add :rotation_id, :binary_id
      add :rotated_at, :utc_datetime
      add :expires_at, :utc_datetime, null: false
      add :revoked_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:mobile_sessions, [:app_id, :installation_id],
             where: "revoked_at IS NULL"
           )

    create index(:mobile_sessions, [:client_id])
  end
end
