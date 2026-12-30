defmodule Delivest.Analytics.Reports.Publication do
  @moduledoc "Fence and publish a staged report snapshot atomically."

  alias Delivest.{Background, Features, Repo}

  def publish(snapshot, feature, branch_id, day, revision, now, context) do
    publish_result(context, fn ->
      {count, _} =
        Repo.query!(
          """
          UPDATE analytics_report_states
          SET snapshot_id=$1::text::uuid, published_at=timezone('UTC',now()),
              source_asof=$2, updated_at=timezone('UTC',now())
          WHERE feature=$3 AND branch_id=$4::text::uuid AND day=$5 AND revision >= $6
            AND (snapshot_id IS NULL OR $6 >
              (SELECT revision FROM analytics_report_snapshots WHERE id=snapshot_id))
          """,
          [snapshot, now, feature, branch_id, day, revision]
        )
        |> then(&{&1.num_rows, &1.rows})

      # A newer calculation may already have won. The old staged snapshot is
      # discarded by the caller; it must not turn the completed job into an error.
      if count in [0, 1], do: :ok
    end)
  end

  def discard_unpublished(snapshot) do
    Repo.query!(
      """
      DELETE FROM analytics_report_snapshots
      WHERE id=$1::text::uuid AND NOT EXISTS
        (SELECT 1 FROM analytics_report_states WHERE snapshot_id=$1::text::uuid)
      """,
      [snapshot]
    )
  end

  defp publish_result(%{deadline: _} = context, fun),
    do: Features.with_enabled(context.feature, context.scope, context.generation, fun)

  defp publish_result(context, fun), do: Background.publish(context, fun)
end
