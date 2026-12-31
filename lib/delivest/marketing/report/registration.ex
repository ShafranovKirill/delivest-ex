defmodule Delivest.Marketing.Report.Registration do
  @moduledoc false
  import Ecto.Query
  alias Delivest.{Features, Repo}
  alias Delivest.Marketing.Policy
  @refresh_seconds 86_400

  def refresh_cutoff(now), do: DateTime.add(now, -@refresh_seconds, :second)

  def register(policy, from_on, to_on, branch_key, opts) do
    with {:ok, generation} <- Features.snapshot("marketing_policies", :franchise) do
      Features.with_enabled("marketing_policies", :franchise, generation, fn ->
        current =
          Repo.one(from p in Policy, where: p.id == ^policy.id, lock: "FOR KEY SHARE")

        if current == nil or current.revision != policy.revision,
          do: Repo.rollback(:stale)

        now = DateTime.utc_now(:microsecond)
        params = [Ecto.UUID.dump!(policy.id), from_on, to_on, branch_key]

        {inserted, _} =
          Repo.insert_all(
            "marketing_report_requests",
            [
              %{
                id: Ecto.UUID.generate() |> Ecto.UUID.dump!(),
                policy_id: hd(params),
                from_on: from_on,
                to_on: to_on,
                branch_key: branch_key,
                status: "pending",
                requested_at: now,
                updated_at: now
              }
            ],
            on_conflict: :nothing,
            conflict_target: [:policy_id, :from_on, :to_on, :branch_key]
          )

        [[id, status, phase, as_of, data]] =
          Repo.query!(
            """
            SELECT id, status, phase, as_of, data FROM marketing_report_requests
            WHERE policy_id=$1 AND from_on=$2 AND to_on=$3 AND branch_key=$4 FOR UPDATE
            """,
            params
          ).rows

        refresh_started? =
          status == "ready" and phase != "cleaning" and
            (Keyword.get(opts, :force, false) or stale?(as_of))

        if refresh_started?, do: begin_refresh(id, now)

        {inserted == 1 or refresh_started?,
         {id, if(refresh_started?, do: "pending", else: status), as_of, data}}
      end)
    end
  end

  def stale?(as_of) when not is_nil(as_of) do
    DateTime.diff(DateTime.utc_now(:microsecond), DateTime.from_naive!(as_of, "Etc/UTC"), :second) >=
      @refresh_seconds
  end

  def stale?(_), do: true

  def begin_refresh(id, now) do
    Repo.query!(
      "UPDATE marketing_report_requests SET status='pending',phase='cleaning',updated_at=$2 WHERE id=$1 AND status='ready'",
      [id, now]
    )

    Repo.query!(
      "UPDATE marketing_report_comparisons SET status='stale',updated_at=$2 WHERE status IN ('pending','ready') AND $1=ANY(member_request_ids)",
      [id, now]
    )
  end
end
