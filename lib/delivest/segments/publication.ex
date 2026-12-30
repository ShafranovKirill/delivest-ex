defmodule Delivest.Segments.Publication do
  @moduledoc false
  alias Delivest.{Background, Features, Repo}

  def publish(states, groups, context) do
    case Background.publish(context, fn ->
           Enum.each(states, &publish_state/1)
           Enum.each(groups, &publish_group/1)
         end) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp publish_state({branch_id, state}) do
    if not Features.still_enabled?("segments", {:branch, branch_id}, state.token),
      do: Repo.rollback(:disabled)

    params = [
      Ecto.UUID.dump!(branch_id),
      Ecto.UUID.dump!(state.snapshot),
      state.token.branch,
      state.token.franchise,
      NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    ]

    result =
      if state.previous_snapshot do
        Repo.query!(
          "UPDATE segment_metric_states SET snapshot_id=$2, feature_generation=$3, parent_generation=$4, last_refreshed_at=$5 WHERE branch_id=$1 AND snapshot_id=$6",
          params ++ [Ecto.UUID.dump!(state.previous_snapshot)]
        )
      else
        Repo.query!(
          "INSERT INTO segment_metric_states(branch_id, snapshot_id, feature_generation, parent_generation, last_refreshed_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT (branch_id) DO NOTHING",
          params
        )
      end

    if result.num_rows != 1, do: Repo.rollback(:stale_snapshot)
  end

  defp publish_group({id, revision, previous_snapshot, snapshot}) do
    result =
      Repo.query!(
        "UPDATE segments SET published_snapshot_id=$4, last_refreshed_at=$5, last_refresh_error=NULL WHERE id=$1 AND revision=$2 AND published_snapshot_id IS NOT DISTINCT FROM $3",
        [
          Ecto.UUID.dump!(id),
          revision,
          if(previous_snapshot, do: Ecto.UUID.dump!(previous_snapshot), else: nil),
          Ecto.UUID.dump!(snapshot),
          DateTime.utc_now() |> DateTime.truncate(:second)
        ]
      )

    if result.num_rows != 1, do: Repo.rollback(:stale_segment)
  end
end
