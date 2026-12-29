defmodule Delivest.Repo.Migrations.RecalculateExtendedWithoutIdentity do
  use Ecto.Migration

  def up do
    # Earlier extended snapshots omitted orders without an identity receipt.
    # Drop their publication pointers so reads cannot present incomplete sales
    # as a complete period. Refresh rebuilds only historically enabled days.
    execute """
    UPDATE analytics_report_states
    SET snapshot_id=NULL,published_at=NULL,source_asof=NULL,
      revision=revision+1,updated_at=timezone('UTC',now())
    WHERE snapshot_id IS NOT NULL AND
      (feature='analytics_extended' OR feature LIKE 'analytics_extended@network:%')
    """
  end

  def down do
    # Previous snapshots were incomplete and must not be republished.
    :ok
  end
end
