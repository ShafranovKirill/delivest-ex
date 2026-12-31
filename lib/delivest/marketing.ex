defmodule Delivest.Marketing do
  @moduledoc "Persistent inactivity policies and their immutable reward issues."
  import Ecto.Query

  alias Delivest.{Background, Features, Identity, Loyalty, Notifications, Repo, Segments}
  alias Delivest.Identity.{Branch, Client, Staff}
  alias Delivest.Marketing.{Issue, Lifecycle, Policy, Queries, SegmentImpact}
  alias Delivest.Oms.{Order, OrderTransition}
  alias Delivest.Promo.{Issuing, PromoCode, Promotion}
  alias Delivest.Relations
  alias Delivest.Segments.Segment

  defdelegate list(staff, opts \\ []), to: Queries
  defdelegate get(staff, id), to: Queries
  defdelegate exclusions(staff, id), to: Queries
  defdelegate search_exclusion_segments(staff, audience_id, term), to: Queries
  defdelegate segment_impact(segment_id), to: SegmentImpact, as: :for_segment

  defdelegate create(
                staff,
                attrs,
                branch_ids \\ [],
                excluded_client_ids \\ [],
                excluded_segment_ids \\ []
              ),
              to: Lifecycle

  defdelegate update(staff, id, attrs, branch_ids, excluded_client_ids, excluded_segment_ids),
    to: Lifecycle

  defdelegate delete(staff, id, expected_revision), to: Lifecycle
  defdelegate activate(staff, id, expected_revision), to: Lifecycle
  defdelegate pause(staff, id, expected_revision), to: Lifecycle

  def preview(%Staff{} = staff, id), do: preview(staff, id, [])

  def recalculate_preview(%Staff{} = staff, id), do: preview(staff, id, force: true)

  def preview_status(%Staff{} = staff, id), do: preview(staff, id, create: false)

  defp preview(%Staff{} = staff, id, opts) do
    force? = Keyword.get(opts, :force, false)
    create? = Keyword.get(opts, :create, true)

    with {:ok, policy} <- get(staff, id),
         true <- Identity.can?(staff, "marketing.manage"),
         :draft <- policy.status,
         {:ok, generation} <- Features.snapshot("marketing_policies", :franchise) do
      row =
        Repo.query!(
          "SELECT policy_revision, segment_revision, feature_generation, segment_snapshot_id, status, eligible_count, completed_at FROM marketing_previews WHERE policy_id=$1",
          [Ecto.UUID.dump!(policy.id)]
        ).rows

      current_snapshot =
        if(policy.segment.published_snapshot_id,
          do: Ecto.UUID.dump!(policy.segment.published_snapshot_id)
        )

      case row do
        [
          [
            revision,
            segment_revision,
            feature_generation,
            snapshot_raw,
            "ready",
            count,
            counted_at
          ]
        ]
        when not force? and revision == policy.revision and
               segment_revision == policy.segment.revision and
               snapshot_raw == current_snapshot and feature_generation == generation.franchise ->
          {:ok,
           %{
             status: :ready,
             eligible_clients: count,
             bonus_points: if(policy.bonus_amount, do: policy.bonus_amount * count),
             sms_cost: nil,
             reward_branch_id: policy.reward_branch_id,
             initial_mode: policy.initial_mode,
             attribution_days: policy.attribution_days,
             counted_at: counted_at
           }}

        [[revision, segment_revision, feature_generation, snapshot_raw, "pending", _, _]]
        when revision == policy.revision and segment_revision == policy.segment.revision and
               snapshot_raw == current_snapshot and feature_generation == generation.franchise ->
          if create?, do: Background.run_now("marketing.preview", :franchise)
          {:ok, %{status: :pending}}

        _ when not create? ->
          {:ok, nil}

        _ ->
          now = DateTime.utc_now(:second)

          request =
            Features.with_enabled("marketing_policies", :franchise, generation, fn ->
              locked = Repo.one(from p in Policy, where: p.id == ^policy.id, lock: "FOR UPDATE")

              if locked == nil or locked.status != :draft or locked.revision != policy.revision,
                do: Repo.rollback(:stale)

              segment =
                Repo.one(from s in Segment, where: s.id == ^locked.segment_id, lock: "FOR SHARE")

              if segment == nil, do: Repo.rollback(:missing_segment)
              policy_raw = Ecto.UUID.dump!(locked.id)

              snapshot_raw =
                if(segment.published_snapshot_id,
                  do: Ecto.UUID.dump!(segment.published_snapshot_id)
                )

              existing =
                Repo.query!(
                  """
                  SELECT policy_revision, segment_revision, feature_generation, segment_snapshot_id, status
                    FROM marketing_previews WHERE policy_id=$1 FOR UPDATE
                  """,
                  [policy_raw]
                ).rows

              if existing == [
                   [
                     locked.revision,
                     segment.revision,
                     generation.franchise,
                     snapshot_raw,
                     "pending"
                   ]
                 ] or
                   (existing == [
                      [
                        locked.revision,
                        segment.revision,
                        generation.franchise,
                        snapshot_raw,
                        "ready"
                      ]
                    ] and not force?) do
                :existing
              else
                snapshot_id =
                  case Segments.lease_snapshot(segment, "marketing_preview", locked.id) do
                    {:ok, id} -> id
                    {:error, reason} -> Repo.rollback(reason)
                  end

                request_raw = Ecto.UUID.dump!(Ecto.UUID.generate())

                Repo.query!(
                  """
                  INSERT INTO marketing_previews (policy_id, request_id, policy_revision,
                    segment_revision, feature_generation, segment_snapshot_id,
                    status, eligible_count, requested_at)
                  VALUES ($1, $2, $3, $4, $5, $6, 'pending', 0, $7)
                  ON CONFLICT (policy_id) DO UPDATE SET request_id=EXCLUDED.request_id,
                    policy_revision=EXCLUDED.policy_revision,
                    segment_revision=EXCLUDED.segment_revision,
                    feature_generation=EXCLUDED.feature_generation,
                    segment_snapshot_id=EXCLUDED.segment_snapshot_id,
                    status='pending', cursor_client_id=NULL, eligible_count=0,
                    requested_at=EXCLUDED.requested_at, completed_at=NULL
                  """,
                  [
                    policy_raw,
                    request_raw,
                    locked.revision,
                    segment.revision,
                    generation.franchise,
                    if(snapshot_id, do: Ecto.UUID.dump!(snapshot_id)),
                    now
                  ]
                )

                :new
              end
            end)

          case request do
            {:ok, :new} ->
              Background.run_now("marketing.preview", :franchise, new_work: true)
              {:ok, %{status: :pending}}

            {:ok, :existing} ->
              Background.run_now("marketing.preview", :franchise)
              {:ok, %{status: :pending}}

            {:error, reason} ->
              {:error, reason}
          end
      end
    else
      false -> {:error, :forbidden}
      {:error, _} = error -> error
      _ -> {:error, :not_draft}
    end
  end

  @doc "A source is current only while its policy, scope, client and purchase cycle remain current."
  def notification_current?(source_id, client_id, phase) when phase in [:send, :show] do
    case Repo.get(Issue, source_id) do
      %Issue{client_id: ^client_id} = issue ->
        policy = Repo.get(Policy, issue.policy_id)
        now = DateTime.utc_now(:second)

        policy &&
          ((policy.status == :active and is_nil(policy.deleted_at)) or
             (phase == :show and not is_nil(policy.deleted_at))) &&
          DateTime.compare(now, issue.expires_at) == :lt &&
          Features.enabled?("marketing_policies", :franchise) &&
          Features.enabled?("marketing_policies", {:branch, issue.branch_id}) &&
          latest_cycle(client_id, branch_scope(policy)) == issue.cycle_order_id &&
          reward_current?(issue, policy, now)

      _ ->
        false
    end
  end

  def notification_current?(_, _, _), do: false

  @doc "Trusted scope and immutable feature epoch of a reward notification source."
  def notification_scope(source_id, client_id) do
    case Repo.get(Issue, source_id) do
      %Issue{client_id: ^client_id} = issue ->
        {:ok, {:branch, issue.branch_id},
         %{franchise: issue.source_generation_franchise, branch: issue.source_generation_branch}}

      _ ->
        :error
    end
  end

  @doc "Batch source currentness for the bounded client notice page."
  def notification_current_many?(source_ids, client_id, :show)
      when is_list(source_ids) and length(source_ids) <= 31 and is_binary(client_id) do
    now = DateTime.utc_now(:second)

    issues =
      Repo.all(
        from i in Issue,
          where: i.id in ^source_ids and i.client_id == ^client_id and i.expires_at > ^now
      )

    policies =
      issues
      |> Enum.map(& &1.policy_id)
      |> Enum.uniq()
      |> then(&Repo.all(from p in Policy, where: p.id in ^&1))
      |> Map.new(&{&1.id, &1})

    branch_ids = Repo.all(from b in Branch, where: is_nil(b.deleted_at), select: b.id)
    enabled = Features.enabled_branches("marketing_policies", branch_ids)
    policy_ids = Map.keys(policies)

    links =
      Repo.all(
        from b in subquery(Relations.link_query(:marketing_policy_branches)),
          where: b.policy_id in type(^policy_ids, {:array, :binary_id}),
          select: {type(b.policy_id, :binary_id), type(b.branch_id, :binary_id)}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    valid_policy_ids =
      policy_ids
      |> Enum.filter(fn id ->
        policy = policies[id]

        (policy.status == :active or not is_nil(policy.deleted_at)) and
          (policy.scope == :franchise or
             (Map.get(links, id, []) != [] and
                Enum.all?(links[id], &MapSet.member?(enabled, &1))))
      end)

    cycles =
      if valid_policy_ids == [] or MapSet.size(enabled) == 0 or
           not Features.enabled?("marketing_policies", :franchise) do
        %{}
      else
        Repo.query!(
          """
          SELECT p.id, cycle.id FROM marketing_policies p
          JOIN LATERAL (
            SELECT o.id FROM orders o
            JOIN order_transitions t ON t.order_id=o.id
            WHERE o.client_id=$1 AND o.status='completed' AND o.deleted_at IS NULL
              AND t.to='completed' AND t.reverted_at IS NULL
              AND o.branch_id=ANY($2::uuid[])
              AND (p.scope='franchise' OR EXISTS (
                SELECT 1 FROM #{Relations.link_sql(:marketing_policy_branches)} pb
                WHERE pb.policy_id=p.id AND pb.branch_id=o.branch_id))
            ORDER BY t.inserted_at DESC, t.id DESC LIMIT 1
          ) cycle ON true WHERE p.id=ANY($3::uuid[])
          """,
          [
            Ecto.UUID.dump!(client_id),
            Enum.map(enabled, &Ecto.UUID.dump!/1),
            Enum.map(valid_policy_ids, &Ecto.UUID.dump!/1)
          ]
        ).rows
        |> Map.new(fn [policy_raw, order_raw] ->
          {Ecto.UUID.load!(policy_raw), Ecto.UUID.load!(order_raw)}
        end)
      end

    candidates =
      issues
      |> Enum.group_by(& &1.policy_id)
      |> Enum.flat_map(fn {policy_id, group} ->
        cycle_id = cycles[policy_id]

        if is_nil(cycle_id) do
          []
        else
          Enum.filter(group, fn issue ->
            issue.cycle_order_id == cycle_id and MapSet.member?(enabled, issue.branch_id) and
              (policies[policy_id].scope == :franchise or
                 issue.branch_id in Map.get(links, policy_id, []))
          end)
        end
      end)

    valid_rewards = current_reward_ids(candidates, policies, now)

    candidates
    |> Enum.filter(&MapSet.member?(valid_rewards, &1.id))
    |> Enum.map(& &1.id)
    |> MapSet.new()
  end

  def notification_current_many?(_, _, _), do: MapSet.new()

  defp current_reward_ids(issues, _policies, now) do
    bonus_ids = for issue <- issues, issue.reward_type == "bonus", do: issue.reward_id

    valid_bonus =
      Repo.all(
        from e in Delivest.Loyalty.Entry,
          where: e.id in ^bonus_ids and e.remaining > 0 and e.expires_at > ^now,
          select: e.id
      )
      |> MapSet.new()

    promo_ids = for issue <- issues, issue.reward_type == "promo", do: issue.reward_id
    codes = Repo.all(from c in PromoCode, where: c.id in ^promo_ids) |> Map.new(&{&1.id, &1})

    promotion_ids =
      codes
      |> Map.values()
      |> Enum.map(& &1.promotion_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    promotions =
      Repo.all(from p in Promotion, where: p.id in ^promotion_ids)
      |> Map.new(&{&1.id, &1})

    redemptions =
      Repo.all(
        from r in "promo_redemptions",
          where: r.promo_code_id in type(^promo_ids, {:array, :binary_id}),
          group_by: r.promo_code_id,
          select: {type(r.promo_code_id, :binary_id), count(r.id)}
      )
      |> Map.new()

    issues
    |> Enum.filter(fn issue ->
      case issue.reward_type do
        "bonus" ->
          MapSet.member?(valid_bonus, issue.reward_id)

        "promo" ->
          code = codes[issue.reward_id]
          promotion = code && promotions[code.promotion_id]

          code && code.client_id == issue.client_id && code.expires_at &&
            DateTime.compare(code.expires_at, now) == :gt &&
            Policy.promotion_live?(promotion, issue.branch_id, now) &&
            Map.get(redemptions, code.id, 0) < code.usage_limit

        _ ->
          false
      end
    end)
    |> Enum.map(& &1.id)
    |> MapSet.new()
  end

  def issue(policy, client_id, context, now \\ DateTime.utc_now(:second))

  def issue(
        %Policy{} = policy,
        client_id,
        %{feature: "marketing_policies", scope: :franchise, generation: %{franchise: _}} = context,
        now
      ) do
    with true <- policy.status == :active and is_nil(policy.deleted_at),
         true <- eligible?(policy, client_id, now),
         {:ok, token} <-
           Features.snapshot("marketing_policies", {:branch, policy.reward_branch_id}),
         :ok <-
           if(token.franchise == context.generation.franchise,
             do: :ok,
             else: {:error, :disabled}
           ),
         {:ok, notifications_token} <-
           Features.snapshot("notifications", {:branch, policy.reward_branch_id}) do
      # Serialize with status completion on this client; do not hold this lock during provider I/O.
      case Background.publish(
             context,
             {:branch, policy.reward_branch_id},
             token,
             [{"notifications", {:branch, policy.reward_branch_id}, notifications_token}],
             fn ->
               client_lock(client_id)
               current = Repo.one(from p in Policy, where: p.id == ^policy.id, lock: "FOR UPDATE")

               if current == nil or current.status != :active or
                    not is_nil(current.deleted_at) or current.revision != policy.revision,
                  do: Repo.rollback(:stale)

               cycle_id = latest_cycle(client_id, branch_scope(current))

               cond do
                 cycle_id == nil ->
                   :skipped

                 not eligible?(current, client_id, now) ->
                   :skipped

                 current.max_issues && current.issued_count >= current.max_issues ->
                   :skipped

                 Repo.exists?(
                   from i in Issue,
                     where:
                       i.policy_id == ^current.id and
                         i.client_id == ^client_id and i.cycle_order_id == ^cycle_id
                 ) ->
                   :skipped

                 true ->
                   case ensure_assignment(current, client_id, cycle_id, now) do
                     :control when current.experiment_mode == :offer -> :control
                     arm -> issue_locked(current, client_id, cycle_id, now, token, arm)
                   end
               end
             end
           ) do
        {:ok, result} -> {:ok, result}
        error -> error
      end
    else
      {:error, :disabled} -> {:error, :disabled}
      _ -> {:ok, :skipped}
    end
  end

  def issue(_, _, _, _), do: {:error, :disabled}

  def report(%Staff{} = staff, id, filters \\ %{}) do
    with {:ok, policy} <- get(staff, id),
         true <- Identity.can?(staff, "marketing.reports"),
         true <- report_branch_allowed?(staff, filters) do
      Delivest.Marketing.Report.request(policy, filters)
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def recalculate_report(%Staff{} = staff, id, filters \\ %{}) do
    with {:ok, policy} <- get(staff, id),
         true <- Identity.can?(staff, "marketing.reports"),
         true <- report_branch_allowed?(staff, filters) do
      Delivest.Marketing.Report.recalculate(policy, filters)
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def report_status(%Staff{} = staff, policy_id, request_id) do
    with {:ok, policy} <- get(staff, policy_id),
         true <- Identity.can?(staff, "marketing.reports"),
         {:ok, result} <- Delivest.Marketing.Report.status(policy, request_id),
         true <- result == nil or report_branch_allowed?(staff, %{branch_id: result.branch_key}) do
      {:ok, if(result, do: Map.delete(result, :branch_key))}
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def comparison_status(%Staff{} = staff, id) do
    with true <- Identity.can?(staff, "marketing.reports"),
         {:ok, result, request_ids} <- Delivest.Marketing.Report.comparison_status(id),
         true <- comparison_requests_allowed?(staff, request_ids) do
      {:ok, result}
    else
      {:ok, nil} -> {:ok, nil}
      _ -> {:error, :forbidden}
    end
  end

  def recalculate_now(%Staff{} = staff) do
    with :ok <- authorize_global_calculation(staff),
         {:ok, _} <- Background.run_now("marketing.evaluate", :franchise) do
      calculation_status(staff)
    end
  end

  def calculation_status(%Staff{} = staff) do
    with :ok <- authorize_global_calculation(staff) do
      Background.calculation_status("marketing.evaluate", :franchise)
    end
  end

  defp authorize_global_calculation(staff) do
    if Identity.can?(staff, "marketing.manage") and Identity.can?(staff, "marketing.network"),
      do: :ok,
      else: {:error, :forbidden}
  end

  defp comparison_requests_allowed?(staff, request_ids) do
    ids = Enum.map(request_ids, &Ecto.UUID.dump!/1)

    rows =
      Repo.query!(
        "SELECT policy_id,branch_key FROM marketing_report_requests WHERE id = ANY($1::uuid[])",
        [ids]
      ).rows

    length(rows) == length(ids) and
      Enum.all?(rows, fn [policy_raw, branch_key] ->
        match?({:ok, _}, get(staff, Ecto.UUID.load!(policy_raw))) and
          report_branch_allowed?(staff, %{branch_id: branch_key})
      end)
  end

  def compare_reports(staff, ids, filters \\ %{})

  def compare_reports(%Staff{} = staff, ids, filters)
      when is_list(ids) and length(ids) in 1..10 do
    with true <- Identity.can?(staff, "marketing.reports"),
         true <- report_branch_allowed?(staff, filters),
         true <- Enum.uniq(ids) == ids,
         results <- Enum.map(ids, &get(staff, &1)),
         true <- Enum.all?(results, &match?({:ok, _}, &1)) do
      Delivest.Marketing.Report.compare(
        Enum.map(results, fn {:ok, policy} -> policy end),
        filters
      )
    else
      _ -> {:error, :forbidden}
    end
  end

  def compare_reports(_, _, _), do: {:error, :forbidden}

  def available_promotions(staff, branch_id, search \\ "")

  def available_promotions(%Staff{} = staff, branch_id, search)
      when is_binary(search) and byte_size(search) <= 100 do
    with {:ok, branch_id} <- Ecto.UUID.cast(branch_id),
         :ok <- Identity.authorize(staff, "marketing.manage", branch_id),
         true <- Features.enabled?("marketing_policies", {:branch, branch_id}) do
      now = DateTime.utc_now(:second)

      query =
        from p in Promotion,
          where:
            p.branch_id == ^branch_id and p.kind == :personal_code and p.enabled and
              is_nil(p.deleted_at) and
              (is_nil(p.starts_at) or p.starts_at <= ^now) and
              (is_nil(p.ends_at) or p.ends_at > ^now),
          order_by: [asc: p.name, asc: p.id],
          limit: 50,
          select: {p.name, p.id}

      query =
        if search == "",
          do: query,
          else: where(query, [p], ilike(p.name, ^("%" <> search <> "%")))

      {:ok, Repo.all(query)}
    else
      _ -> {:error, :forbidden}
    end
  end

  def available_promotions(_, _, _), do: {:error, :forbidden}

  defp report_branch_allowed?(staff, filters) when is_map(filters) do
    case Map.get(filters, :branch_id, Map.get(filters, "branch_id")) do
      nil ->
        true

      "" ->
        true

      "all" ->
        true

      id ->
        Identity.authorize(staff, "marketing.reports", id) == :ok and
          Features.enabled?("marketing_policies", {:branch, id})
    end
  end

  defp report_branch_allowed?(_, _), do: false

  defp ensure_assignment(%Policy{experiment_mode: :none}, _client_id, _cycle_id, _now),
    do: :treatment

  defp ensure_assignment(policy, client_id, cycle_id, now) do
    key = Enum.join([policy.id, client_id], ":")
    <<bucket::unsigned-big-32, _::binary>> = :crypto.hash(:sha256, key)
    arm = if rem(bucket, 100) < policy.holdout_percent, do: "control", else: "treatment"

    Repo.query!(
      """
      INSERT INTO marketing_experiment_assignments
        (id, policy_id, client_id, cycle_order_id, policy_revision, arm, inserted_at, updated_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$7)
      ON CONFLICT (policy_id, client_id) DO NOTHING
      """,
      [
        Ecto.UUID.dump!(Ecto.UUID.generate()),
        Ecto.UUID.dump!(policy.id),
        Ecto.UUID.dump!(client_id),
        Ecto.UUID.dump!(cycle_id),
        policy.revision,
        arm,
        now
      ]
    )

    [[stored]] =
      Repo.query!(
        "SELECT arm FROM marketing_experiment_assignments WHERE policy_id=$1 AND client_id=$2",
        [Ecto.UUID.dump!(policy.id), Ecto.UUID.dump!(client_id)]
      ).rows

    String.to_existing_atom(stored)
  end

  defp issue_locked(policy, client_id, cycle_id, now, token, arm) do
    expires_at = DateTime.add(now, policy.reward_ttl_days, :day)
    until_at = DateTime.add(now, policy.attribution_days, :day)

    {inserted, rows} =
      Repo.insert_all(
        Issue,
        [
          %{
            id: Ecto.UUID.generate(),
            policy_id: policy.id,
            client_id: client_id,
            cycle_order_id: cycle_id,
            branch_id: policy.reward_branch_id,
            reward_type: if(policy.promotion_id, do: "promo", else: "bonus"),
            reward_amount: policy.bonus_amount,
            issued_at: now,
            expires_at: expires_at,
            attribution_until: until_at,
            policy_revision: policy.revision,
            source_generation_franchise: token.franchise,
            source_generation_branch: token.branch,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: :nothing,
        conflict_target: [:policy_id, :client_id, :cycle_order_id],
        returning: true
      )

    if inserted != 1, do: Repo.rollback(:already_issued)
    [issue] = rows

    client = Repo.get!(Client, client_id)

    reward =
      if policy.promotion_id do
        promotion =
          Repo.one(
            from p in Promotion,
              where: p.id == ^policy.promotion_id,
              lock: "FOR SHARE"
          )

        if not Policy.promotion_live?(promotion, policy.reward_branch_id, now),
          do: Repo.rollback(:promotion_unavailable)

        Issuing.issue_system(promotion, client, expires_at)
      else
        Loyalty.grant_system(
          policy.reward_branch_id,
          client_id,
          policy.bonus_amount,
          expires_at,
          "marketing issue #{issue.id}"
        )
      end

    reward =
      case reward do
        {:ok, value} -> value
        {:error, reason} -> Repo.rollback(reason)
      end

    Repo.update!(Ecto.Changeset.change(issue, reward_id: reward.id))

    Repo.update_all(from(p in Policy, where: p.id == ^policy.id),
      inc: [issued_count: 1],
      set: [last_error: nil]
    )

    cta =
      if policy.promotion_id,
        do: %{type: "apply_promo", value: reward.code},
        else: %{type: "show_bonus", value: Integer.to_string(policy.bonus_amount)}

    case if(arm == :control and policy.experiment_mode == :message,
           do: {:ok, :suppressed},
           else:
             Notifications.publish(
               client_id,
               %{title: policy.message_title, body: policy.message_body, cta: cta},
               idempotency_key: issue.id,
               source_type: "marketing_reward",
               source_id: issue.id,
               branch_id: policy.reward_branch_id,
               expires_at: expires_at,
               channels:
                 Enum.map(policy.channels, fn
                   "in_app" -> :in_app
                   "push" -> :push
                   "native_push" -> :native_push
                   "sms" -> :sms
                 end)
             )
         ) do
      {:ok, _} -> issue
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp eligible?(policy, client_id, now, candidate_member? \\ false) do
    segment = Repo.get(Segment, policy.segment_id)
    cycle = latest_order(client_id, branch_scope(policy))

    segment && (candidate_member? or Segments.published_member?(segment, client_id)) &&
      not excluded?(policy, client_id) && cycle &&
      DateTime.diff(now, cycle.completed_at, :second) >= policy.inactivity_days * 86_400 &&
      not suppressed?(policy.id, client_id, cycle.id) &&
      Features.enabled?("marketing_policies", {:branch, policy.reward_branch_id})
  end

  defp suppressed?(policy_id, client_id, cycle_id) do
    Repo.exists?(
      from s in "marketing_suppressions",
        where:
          s.policy_id == type(^policy_id, :binary_id) and
            s.client_id == type(^client_id, :binary_id) and
            s.cycle_order_id == type(^cycle_id, :binary_id)
    )
  end

  defp excluded?(policy, client_id) do
    direct =
      Repo.exists?(
        from e in subquery(Relations.link_query(:marketing_policy_excluded_clients)),
          where:
            e.policy_id == type(^policy.id, :binary_id) and
              e.client_id == type(^client_id, :binary_id)
      )

    groups =
      Repo.all(
        from e in subquery(Relations.link_query(:marketing_policy_excluded_segments)),
          where: e.policy_id == type(^policy.id, :binary_id),
          select: e.segment_id
      )

    direct or
      Enum.any?(groups, fn id ->
        case Repo.get(Segment, id) do
          nil -> false
          segment -> Segments.published_member?(segment, client_id)
        end
      end)
  end

  defp latest_cycle(client_id, branches) do
    case latest_order(client_id, branches) do
      nil -> nil
      order -> order.id
    end
  end

  defp latest_order(client_id, branches) do
    Repo.one(
      from o in Order,
        join: t in OrderTransition,
        on: t.order_id == o.id,
        where:
          o.client_id == ^client_id and o.status == :completed and is_nil(o.deleted_at) and
            t.to == :completed and is_nil(t.reverted_at) and o.branch_id in ^branches,
        order_by: [desc: t.inserted_at, desc: t.id],
        limit: 1,
        select: %{id: o.id, completed_at: t.inserted_at}
    )
  end

  defp branch_scope(policy) do
    case policy.scope do
      :branches ->
        ids =
          Repo.all(
            from b in subquery(Relations.link_query(:marketing_policy_branches)),
              where: b.policy_id == type(^policy.id, :binary_id),
              select: type(b.branch_id, :binary_id)
          )

        if Enum.all?(ids, &Features.enabled?("marketing_policies", {:branch, &1})),
          do: ids,
          else: []

      :franchise ->
        Repo.all(from b in Branch, where: is_nil(b.deleted_at), select: b.id)
        |> Enum.filter(&Features.enabled?("marketing_policies", {:branch, &1}))
    end
  end

  defp reward_current?(%Issue{reward_type: "bonus"} = issue, _policy, now) do
    Repo.exists?(
      from e in Delivest.Loyalty.Entry,
        where:
          e.id == ^issue.reward_id and e.client_id == ^issue.client_id and
            e.remaining > 0 and e.expires_at > ^now
    )
  end

  defp reward_current?(%Issue{reward_type: "promo"} = issue, _policy, now) do
    code = Repo.get(PromoCode, issue.reward_id)
    promotion = code && Repo.get(Promotion, code.promotion_id)

    code && code.client_id == issue.client_id && code.expires_at &&
      DateTime.compare(code.expires_at, now) == :gt &&
      Policy.promotion_live?(promotion, issue.branch_id, now) &&
      Repo.aggregate(
        from(r in "promo_redemptions",
          where: r.promo_code_id == type(^code.id, :binary_id)
        ),
        :count,
        :id
      ) < code.usage_limit
  end

  defp reward_current?(_, _, _), do: false

  def preview_eligible?(%Policy{} = policy, client_id, now),
    do: eligible?(policy, client_id, now, true)

  @doc "Select candidate snapshot members with fixed-query batch reads; issuance rechecks under locks."
  def candidate_state(%Policy{} = policy, ids, now) when is_list(ids) and length(ids) <= 250 do
    branches = branch_scope(policy)

    if ids == [] or branches == [] or
         not Features.enabled?("marketing_policies", {:branch, policy.reward_branch_id}) do
      %{eligible_ids: [], eligible_cycles: [], excluded_cycles: []}
    else
      raw_ids = Enum.map(ids, &Ecto.UUID.dump!/1)
      policy_raw = Ecto.UUID.dump!(policy.id)

      excluded_raw =
        Repo.query!(
          """
          SELECT client_id FROM #{Relations.link_sql(:marketing_policy_excluded_clients)} AS excluded_clients
            WHERE policy_id=$1 AND client_id=ANY($2::uuid[])
          UNION
          SELECT m.client_id FROM #{Relations.link_sql(:marketing_policy_excluded_segments)} e
            JOIN segments s ON s.id=e.segment_id AND s.kind='manual'
            JOIN #{Relations.link_sql(:segment_manual_members)} m ON m.segment_id=s.id
            WHERE e.policy_id=$1 AND m.client_id=ANY($2::uuid[])
          UNION
          SELECT m.client_id FROM #{Relations.link_sql(:marketing_policy_excluded_segments)} e
            JOIN segments s ON s.id=e.segment_id AND s.kind='dynamic'
            JOIN segment_dynamic_members m ON m.segment_id=s.id
              AND m.snapshot_id=s.published_snapshot_id
            WHERE e.policy_id=$1 AND m.client_id=ANY($2::uuid[])
          """,
          [policy_raw, raw_ids]
        ).rows

      excluded =
        excluded_raw
        |> Enum.map(fn [raw] -> Ecto.UUID.load!(raw) end)
        |> MapSet.new()

      cycles =
        Repo.all(
          from o in Order,
            join: t in OrderTransition,
            on: t.order_id == o.id,
            where:
              o.client_id in ^ids and o.branch_id in ^branches and
                o.status == :completed and is_nil(o.deleted_at) and
                t.to == :completed and is_nil(t.reverted_at),
            distinct: o.client_id,
            order_by: [asc: o.client_id, desc: t.inserted_at, desc: t.id],
            select: {o.client_id, o.id, t.inserted_at}
        )
        |> Map.new(fn {client_id, order_id, completed_at} ->
          {client_id, {order_id, completed_at}}
        end)

      suppressed =
        Repo.query!(
          """
          SELECT client_id, cycle_order_id FROM marketing_suppressions
            WHERE policy_id=$1 AND client_id=ANY($2::uuid[])
          """,
          [policy_raw, raw_ids]
        ).rows
        |> MapSet.new(fn [client_raw, cycle_raw] ->
          {Ecto.UUID.load!(client_raw), Ecto.UUID.load!(cycle_raw)}
        end)

      excluded_cycles =
        for id <- ids,
            MapSet.member?(excluded, id),
            {cycle_id, _} <- [cycles[id]],
            do: {id, cycle_id}

      eligible_ids =
        Enum.filter(ids, fn id ->
          case cycles[id] do
            {cycle_id, completed_at} ->
              not MapSet.member?(excluded, id) and
                DateTime.diff(now, completed_at, :second) >= policy.inactivity_days * 86_400 and
                not MapSet.member?(suppressed, {id, cycle_id})

            nil ->
              false
          end
        end)

      %{
        eligible_ids: eligible_ids,
        eligible_cycles: Enum.map(eligible_ids, fn id -> {id, elem(cycles[id], 0)} end),
        excluded_cycles: excluded_cycles
      }
    end
  end

  defp client_lock(client_id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 17))", [
      "marketing-client:" <> client_id
    ])
  end

  @doc "Serialize a new completed order with an in-flight inactivity grant."
  def lock_completion(client_id, branch_id) when is_binary(client_id) do
    if Features.enabled?("marketing_policies", {:branch, branch_id}), do: client_lock(client_id)
    :ok
  end

  def lock_completion(_, _), do: :ok
end
