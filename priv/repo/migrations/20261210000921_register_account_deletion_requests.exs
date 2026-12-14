defmodule Delivest.Repo.Migrations.RegisterAccountDeletionRequests do
  use Ecto.Migration

  def change do
    alter table(:phone_confirmations) do
      add :purpose, :string, null: false, default: "login"
    end

    create constraint(:phone_confirmations, :phone_confirmations_supported_purpose,
             check: "purpose IN ('login', 'account_deletion')"
           )

    create table(:account_deletion_requests, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :client_id, references(:clients, type: :binary_id, on_delete: :delete_all), null: false
      add :submitted_at, :utc_datetime, null: false
    end

    create unique_index(:account_deletion_requests, [:client_id])
  end
end
