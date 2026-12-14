defmodule Delivest.Repo.Migrations.TrackRefundReconciliation do
  use Ecto.Migration

  def change do
    alter table(:order_refunds) do
      add :provider_attempted_at, :utc_datetime
      add :reconciliation_error, :string
    end

    # Legacy jobs which may have sent a POST must resume with a lookup.
    execute(
      """
      UPDATE order_refunds r SET provider_attempted_at = r.updated_at
      WHERE r.provider = 'yookassa' AND r.status = 'pending' AND r.external_id IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM oban_jobs j
          WHERE j.worker = 'Delivest.Payments.Online.RefundWorker'
            AND j.args->>'refund_id' = r.id::text AND j.attempt = 0
            AND j.state IN ('available', 'scheduled')
        )
      """,
      "SELECT 1"
    )
  end
end
