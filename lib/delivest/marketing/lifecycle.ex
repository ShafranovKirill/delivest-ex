defmodule Delivest.Marketing.Lifecycle do
  @moduledoc "Policy commands guarded by the current gate and the expected policy revision."
  import Ecto.Query

  alias Delivest.{Audit, Features, Identity, Loyalty, Repo, Segments}
  alias Delivest.Identity.{Branch, Client, Staff}
  alias Delivest.Marketing.{Issue, Policy, Queries}
  alias Delivest.Promo.Promotion
  alias Delivest.Relations
  alias Delivest.Segments.Segment

  def create(
        %Staff{} = staff,
        attrs,
        branch_ids \\ [],
        excluded_client_ids \\ [],
        excluded_segment_ids \\ []
      ) do
    attrs = normalize_policy_attrs(attrs)

    with {:ok, token} <- Features.snapshot("marketing_policies", :franchise),
         {:ok, branches, segment} <- validate_policy(staff, attrs, branch_ids),
         {:ok, excludes} <-
           validate_exclusions(excluded_client_ids, excluded_segment_ids, segment) do
      policy = Policy.changeset(%Policy{}, attrs)

      case Features.with_enabled("marketing_policies", :franchise, token, fn ->
             case Repo.insert(policy) do
               {:ok, saved} ->
                 if branches != [],
                   do:
                     Relations.link_attach!(
                       Repo,
                       :marketing_policy_branches,
                       saved.id,
                       Enum.map(branches, & &1.id)
                     )

                 save_exclusions(saved.id, excludes)
                 audit(saved, staff.id, "created", %{})
                 %{saved | branches: branches}

               {:error, changeset} ->
                 Repo.rollback(changeset)
             end
           end) do
        {:ok, saved} -> {:ok, saved}
        error -> error
      end
    end
  end

  def update(%Staff{} = staff, id, attrs, branch_ids, excluded_client_ids, excluded_segment_ids) do
    attrs = normalize_policy_attrs(attrs)

    with {:ok, current} <- Queries.get(staff, id),
         true <- current.status in [:draft, :paused] and is_nil(current.deleted_at),
         true <- expected_revision?(current, attrs),
         {:ok, token} <- Features.snapshot("marketing_policies", :franchise),
         {:ok, branches, segment} <- validate_policy(staff, attrs, branch_ids),
         :ok <- immutable_policy_fields(current, attrs, branches),
         {:ok, excludes} <-
           validate_exclusions(excluded_client_ids, excluded_segment_ids, segment) do
      case Features.with_enabled("marketing_policies", :franchise, token, fn ->
             locked = Repo.one(from p in Policy, where: p.id == ^current.id, lock: "FOR UPDATE")

             if locked == nil or locked.revision != current.revision or
                  locked.status not in [:draft, :paused] or not is_nil(locked.deleted_at),
                do: Repo.rollback(:stale)

             if locked.activated_at &&
                  (locked.scope != current.scope or locked.initial_mode != current.initial_mode or
                     locked.experiment_mode !=
                       Ecto.Changeset.get_field(Policy.changeset(locked, attrs), :experiment_mode) or
                     locked.holdout_percent !=
                       Ecto.Changeset.get_field(Policy.changeset(locked, attrs), :holdout_percent)),
                do: Repo.rollback(:stale)

             changeset =
               locked
               |> Policy.changeset(attrs)
               |> Ecto.Changeset.put_change(:revision, locked.revision + 1)

             changeset =
               if locked.status == :paused and
                    (locked.initial_mode != :future_only or locked.baseline_complete) do
                 changeset
                 |> Ecto.Changeset.put_change(:cursor_client_id, nil)
                 |> Ecto.Changeset.put_change(:evaluated_run_id, nil)
               else
                 if locked.status == :paused,
                   do: Ecto.Changeset.put_change(changeset, :evaluated_run_id, nil),
                   else: changeset
               end

             case Repo.update(changeset) do
               {:ok, saved} ->
                 sync_branches(saved.id, branches)

                 clear_exclusions(saved.id)
                 save_exclusions(saved.id, excludes)
                 audit(saved, staff.id, "updated", %{})
                 %{saved | branches: branches}

               {:error, changeset} ->
                 Repo.rollback(changeset)
             end
           end) do
        {:ok, saved} -> {:ok, saved}
        error -> error
      end
    else
      false -> {:error, :stale}
      error -> error
    end
  end

  defp immutable_policy_fields(%Policy{activated_at: nil}, _attrs, _branches), do: :ok

  defp immutable_policy_fields(policy, attrs, branches) do
    scope = Map.get(attrs, "scope", policy.scope)
    branch_ids = Enum.sort(Enum.map(branches, & &1.id))
    current_ids = Enum.sort(Enum.map(policy.branches, & &1.id))
    initial_mode = Map.get(attrs, "initial_mode", policy.initial_mode)

    cond do
      scope not in [policy.scope, Atom.to_string(policy.scope)] or branch_ids != current_ids ->
        {:error, :immutable_policy_scope}

      initial_mode not in [policy.initial_mode, Atom.to_string(policy.initial_mode)] ->
        {:error, :immutable_initial_mode}

      true ->
        :ok
    end
  end

  def delete(%Staff{} = staff, id, expected_revision) do
    with {:ok, policy} <- Queries.get(staff, id),
         true <- is_nil(policy.deleted_at),
         :ok <- delete_authorized?(staff, policy),
         true <- revision_matches?(policy, expected_revision),
         {:ok, token} <- Features.snapshot("marketing_policies", :franchise) do
      Features.with_enabled("marketing_policies", :franchise, token, fn ->
        locked = Repo.one(from p in Policy, where: p.id == ^policy.id, lock: "FOR UPDATE")

        if locked == nil or locked.revision != policy.revision or not is_nil(locked.deleted_at),
          do: Repo.rollback(:stale)

        unstarted? =
          locked.status == :draft and is_nil(locked.activated_at) and locked.issued_count == 0 and
            not Repo.exists?(from i in Issue, where: i.policy_id == ^locked.id)

        if unstarted? do
          clear_exclusions(locked.id)
          Relations.link_replace!(Repo, :marketing_policy_branches, locked.id, [])

          for table <- [
                "marketing_suppressions",
                "marketing_exclusions",
                "marketing_policy_audits"
              ] do
            Repo.delete_all(
              from row in table, where: row.policy_id == type(^locked.id, :binary_id)
            )
          end

          Segments.release_snapshot("marketing_preview", locked.id)

          case Audit.record(staff, "marketing.policy_deleted", :franchise,
                 metadata: %{policy_id: locked.id, name: locked.name, revision: locked.revision}
               ) do
            {:ok, _} -> :ok
            {:error, _} -> Repo.rollback(:audit_failed)
          end

          Repo.delete!(locked)
          :deleted
        else
          archived =
            Repo.update!(
              Ecto.Changeset.change(locked,
                status: :paused,
                deleted_at: DateTime.utc_now(:second),
                revision: locked.revision + 1
              )
            )

          audit(archived, staff.id, "deleted", %{})
          :archived
        end
      end)
    else
      false -> {:error, :stale}
      error -> error
    end
  end

  defp delete_authorized?(staff, policy) do
    branches = [policy.reward_branch_id | Enum.map(policy.branches, & &1.id)] |> Enum.uniq()

    if Identity.can?(staff, "marketing.delete") and
         Enum.all?(branches, &(Identity.authorize(staff, "marketing.delete", &1) == :ok)),
       do: :ok,
       else: {:error, :forbidden}
  end

  defp revision_matches?(policy, expected),
    do: expected == policy.revision or expected == Integer.to_string(policy.revision)

  def activate(%Staff{} = staff, id, expected_revision) do
    change_status(staff, id, :active, expected_revision)
  end

  def pause(%Staff{} = staff, id, expected_revision) do
    change_status(staff, id, :paused, expected_revision)
  end

  defp change_status(staff, id, status, expected_revision) do
    with {:ok, policy} <- Queries.get(staff, id),
         true <- Identity.can?(staff, "marketing.manage"),
         true <- is_nil(policy.deleted_at),
         true <-
           expected_revision == policy.revision or
             expected_revision == Integer.to_string(policy.revision),
         true <- status == :paused or policy.status in [:draft, :paused],
         {:ok, token} <- Features.snapshot("marketing_policies", :franchise) do
      case Features.with_enabled("marketing_policies", :franchise, token, fn ->
             locked = Repo.one(from p in Policy, where: p.id == ^policy.id, lock: "FOR UPDATE")

             if locked == nil or locked.revision != policy.revision or
                  not is_nil(locked.deleted_at) or
                  (status == :active and locked.status not in [:draft, :paused]),
                do: Repo.rollback(:stale)

             now = DateTime.utc_now(:second)

             next_status =
               if status == :active and locked.initial_mode == :future_only and
                    not locked.baseline_complete,
                  do: :initializing,
                  else: status

             segment =
               Repo.one!(from s in Segment, where: s.id == ^locked.segment_id, lock: "FOR SHARE")

             preview_request_id =
               if status == :active and locked.status == :draft do
                 preview =
                   Repo.query!(
                     """
                     SELECT request_id FROM marketing_previews WHERE policy_id=$1 AND policy_revision=$2
                       AND segment_revision=$3 AND feature_generation=$4
                       AND segment_snapshot_id IS NOT DISTINCT FROM $5
                       AND status='ready'
                     """,
                     [
                       Ecto.UUID.dump!(locked.id),
                       locked.revision,
                       segment.revision,
                       token.franchise,
                       if(segment.published_snapshot_id,
                         do: Ecto.UUID.dump!(segment.published_snapshot_id)
                       )
                     ]
                   ).rows

                 if preview == [], do: Repo.rollback(:preview_required)
                 [[request_raw]] = preview
                 Ecto.UUID.load!(request_raw)
               else
                 nil
               end

             baseline_snapshot_id =
               if next_status == :initializing do
                 preview_request_id || locked.baseline_snapshot_id
               else
                 locked.baseline_snapshot_id
               end

             updated =
               Repo.update!(
                 Ecto.Changeset.change(locked,
                   status: next_status,
                   revision: locked.revision + 1,
                   activated_at: if(locked.activated_at, do: locked.activated_at, else: now),
                   baseline_snapshot_id: baseline_snapshot_id,
                   cursor_client_id:
                     if(locked.status == :draft, do: nil, else: locked.cursor_client_id)
                 )
               )

             audit(updated, staff.id, Atom.to_string(status), %{})
             updated
           end) do
        {:ok, updated} -> {:ok, updated}
        error -> error
      end
    else
      false -> {:error, :stale}
      error -> error
    end
  end

  defp validate_policy(staff, attrs, branch_ids) do
    scope = Map.get(attrs, "scope", Map.get(attrs, :scope))
    segment_id = Map.get(attrs, "segment_id", Map.get(attrs, :segment_id))
    reward_branch_id = Map.get(attrs, "reward_branch_id", Map.get(attrs, :reward_branch_id))
    promotion_id = Map.get(attrs, "promotion_id", Map.get(attrs, :promotion_id))
    bonus = Map.get(attrs, "bonus_amount", Map.get(attrs, :bonus_amount))

    with true <- Identity.can?(staff, "marketing.manage"),
         {:ok, segment_uuid} <- Ecto.UUID.cast(segment_id),
         %Segment{} = segment <- Repo.get(Segment, segment_uuid) |> Segments.preload_branches(),
         {:ok, reward_uuid} <- Ecto.UUID.cast(reward_branch_id),
         %Branch{deleted_at: nil} <- Repo.get(Branch, reward_uuid),
         :ok <- Identity.authorize(staff, "marketing.manage", reward_uuid),
         true <- Features.enabled?("marketing_policies", {:branch, reward_uuid}),
         {:ok, ids} <- canonical_ids(branch_ids),
         true <- valid_scope?(staff, scope, ids, segment, reward_uuid),
         :ok <- valid_reward(promotion_id, bonus, reward_uuid) do
      branches = Repo.all(from b in Branch, where: b.id in ^ids and is_nil(b.deleted_at))
      {:ok, branches, segment}
    else
      _ -> {:error, :invalid_policy_scope_or_reward}
    end
  end

  defp valid_scope?(staff, scope, ids, segment, reward_branch) do
    cond do
      scope in [:franchise, "franchise"] ->
        ids == [] and segment.scope == :franchise and
          Identity.can?(staff, "marketing.network")

      scope in [:branches, "branches"] ->
        ids != [] and reward_branch in ids and
          segment.scope == :branches and
          Enum.sort(ids) == Enum.sort(Enum.map(segment.branches, & &1.id)) and
          Enum.all?(
            ids,
            &(Features.enabled?("marketing_policies", {:branch, &1}) and
                Identity.authorize(staff, "marketing.manage", &1) == :ok)
          )

      true ->
        false
    end
  end

  defp valid_reward(nil, bonus, branch) when is_integer(bonus) and bonus > 0 do
    if Loyalty.enabled?(branch), do: :ok, else: {:error, :points_unavailable}
  end

  defp valid_reward(id, nil, branch) when is_binary(id) do
    case Repo.get(Promotion, id) do
      %Promotion{} = promotion ->
        if Policy.promotion_live?(promotion, branch, DateTime.utc_now(:second)),
          do: :ok,
          else: {:error, :invalid_promotion}

      _ ->
        {:error, :invalid_promotion}
    end
  end

  defp valid_reward(_, _, _), do: {:error, :invalid_reward}

  defp validate_exclusions(client_ids, segment_ids, audience) do
    with {:ok, clients} <- canonical_ids(client_ids),
         {:ok, segments} <- canonical_ids(segment_ids),
         true <- Enum.all?(clients, &Repo.exists?(from c in Client, where: c.id == ^&1)),
         true <-
           Enum.all?(segments, fn id ->
             case Repo.get(Segment, id) do
               %Segment{scope: scope} when scope == audience.scope -> true
               _ -> false
             end
           end) do
      {:ok, {clients, segments}}
    else
      _ -> {:error, :invalid_exclusions}
    end
  end

  defp canonical_ids(ids) when is_list(ids) and length(ids) <= 1000 do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case Ecto.UUID.cast(id) do
        {:ok, uuid} -> {:cont, {:ok, [uuid | acc]}}
        _ -> {:halt, {:error, :invalid_id}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.uniq(values)}
      error -> error
    end
  end

  defp canonical_ids(_), do: {:error, :invalid_id}

  defp save_exclusions(policy_id, {clients, segments}) do
    if clients != [],
      do: Relations.link_attach!(Repo, :marketing_policy_excluded_clients, policy_id, clients)

    if segments != [],
      do: Relations.link_attach!(Repo, :marketing_policy_excluded_segments, policy_id, segments)
  end

  defp sync_branches(policy_id, branches) do
    desired = MapSet.new(Enum.map(branches, & &1.id))

    existing =
      Repo.all(
        from link in subquery(Relations.link_query(:marketing_policy_branches)),
          where: link.policy_id == ^policy_id,
          select: link.branch_id
      )
      |> MapSet.new()

    removed = MapSet.to_list(MapSet.difference(existing, desired))
    added = MapSet.to_list(MapSet.difference(desired, existing))

    if removed != [],
      do: Relations.link_detach!(Repo, :marketing_policy_branches, policy_id, removed)

    if added != [], do: Relations.link_attach!(Repo, :marketing_policy_branches, policy_id, added)
  end

  defp clear_exclusions(policy_id) do
    Relations.link_replace!(Repo, :marketing_policy_excluded_clients, policy_id, [])
    Relations.link_replace!(Repo, :marketing_policy_excluded_segments, policy_id, [])
  end

  defp audit(policy, actor_id, action, details) do
    Repo.insert_all("marketing_policy_audits", [
      %{
        id: Ecto.UUID.dump!(Ecto.UUID.generate()),
        policy_id: Ecto.UUID.dump!(policy.id),
        actor_id: Ecto.UUID.dump!(actor_id),
        action: action,
        revision: policy.revision,
        details: details,
        inserted_at: DateTime.utc_now(:second)
      }
    ])
  end

  defp expected_revision?(policy, attrs) do
    expected = Map.get(attrs, "expected_revision", Map.get(attrs, :expected_revision))
    expected == policy.revision or expected == Integer.to_string(policy.revision)
  end

  defp normalize_policy_attrs(attrs) do
    atom_keys =
      for {key, value} <- attrs, is_atom(key), into: %{}, do: {Atom.to_string(key), value}

    string_keys = for {key, value} <- attrs, is_binary(key), into: %{}, do: {key, value}
    attrs = Map.merge(atom_keys, string_keys)
    amount = Map.get(attrs, "bonus_amount")

    amount =
      if is_binary(amount) and amount != "" do
        case Integer.parse(amount) do
          {number, ""} -> number
          _ -> amount
        end
      else
        amount
      end

    attrs
    |> Map.put("bonus_amount", if(amount == "", do: nil, else: amount))
    |> Map.update("promotion_id", nil, &if(&1 == "", do: nil, else: &1))
  end
end
