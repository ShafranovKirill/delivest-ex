defmodule Delivest.Repo.Migrations.AddPaymentCaptureAttempts do
  use Ecto.Migration

  def change do
    create table(:payment_capture_attempts, primary_key: false) do
      add :payment_id, references(:order_payments, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :event_id, references(:domain_events, type: :uuid, on_delete: :nilify_all)
      add :external_id, :string, null: false
      add :amount, :integer, null: false
      add :shop_id, :string
      add :idempotency_key, :string, null: false
      add :claim_token, :uuid
      add :lease_until, :utc_datetime_usec
      add :finished_at, :utc_datetime_usec
    end

    create unique_index(:payment_capture_attempts, [:event_id], where: "finished_at IS NULL")
  end
end
