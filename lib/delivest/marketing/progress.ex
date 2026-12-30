defmodule Delivest.Marketing.Progress do
  @moduledoc false
  import Ecto.Query
  alias Delivest.{Background, Repo}
  alias Delivest.Marketing.Policy
  @page 25

  def page_size, do: @page

  def save_progress(policy, run_id, ids, excluded_cycles, context) do
    case Background.publish(context, fn ->
           active_run =
             case Repo.query!(
                    "SELECT run_id FROM marketing_evaluation_states WHERE id=1 FOR SHARE"
                  ).rows do
               [[value]] -> value
               _ -> nil
             end

           locked = Repo.one(from p in Policy, where: p.id == ^policy.id, lock: "FOR UPDATE")

           unless locked && locked.revision == policy.revision &&
                    locked.status == policy.status &&
                    locked.cursor_client_id == policy.cursor_client_id &&
                    active_run == Ecto.UUID.dump!(run_id) &&
                    locked.evaluated_run_id != run_id do
             Repo.rollback(:stale)
           end

           if excluded_cycles != [] do
             Repo.insert_all(
               "marketing_exclusions",
               Enum.map(excluded_cycles, fn {client_id, cycle_id} ->
                 %{
                   policy_id: Ecto.UUID.dump!(policy.id),
                   client_id: Ecto.UUID.dump!(client_id),
                   cycle_order_id: Ecto.UUID.dump!(cycle_id),
                   reason: "policy_exclusion",
                   inserted_at: DateTime.utc_now(:second)
                 }
               end),
               on_conflict: :nothing
             )
           end

           if locked.status == :initializing and ids != [] do
             Repo.query!(
               """
               INSERT INTO marketing_suppressions
                 (policy_id, client_id, cycle_order_id, reason, inserted_at)
               SELECT policy_id, client_id, cycle_order_id, 'initial_future_only', now()
               FROM marketing_baseline_members
               WHERE policy_id=$1 AND request_id=$2 AND client_id=ANY($3::uuid[])
               ON CONFLICT DO NOTHING
               """,
               [
                 Ecto.UUID.dump!(policy.id),
                 Ecto.UUID.dump!(policy.baseline_snapshot_id),
                 Enum.map(ids, &Ecto.UUID.dump!/1)
               ]
             )
           end

           done = length(ids) < @page

           attrs =
             if done do
               %{
                 cursor_client_id: nil,
                 evaluated_run_id: run_id,
                 baseline_complete: locked.status == :initializing or locked.baseline_complete,
                 status: if(locked.status == :initializing, do: :active, else: locked.status)
               }
             else
               %{cursor_client_id: List.last(ids)}
             end

           Repo.update!(Ecto.Changeset.change(locked, attrs))

           :ok
         end) do
      {:ok, :ok} ->
        :ok

      {:error, :disabled} ->
        {:error, :disabled}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
