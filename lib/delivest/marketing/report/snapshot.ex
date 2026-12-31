defmodule Delivest.Marketing.Report.Snapshot do
  @moduledoc false
  alias Delivest.Repo
  alias Delivest.Relations

  def publish_snapshot(request) do
    [
      [
        issued,
        bonus,
        in_app,
        push_sent,
        push_unknown,
        push_skipped,
        native_sent,
        native_unknown,
        native_skipped,
        sms_unavailable,
        clicked,
        orders,
        revenue,
        web_orders,
        android_orders,
        unknown_orders,
        promo_count,
        promo_discount
      ]
    ] =
      Repo.query!(
        """
        SELECT COALESCE(sum(issued),0)::bigint, COALESCE(sum(bonus_points_issued),0)::bigint,
          COALESCE(sum(in_app_available),0), COALESCE(sum(push_provider_accepted),0),
          COALESCE(sum(push_unknown),0), COALESCE(sum(push_skipped),0),
          COALESCE(sum(native_push_provider_accepted),0), COALESCE(sum(native_push_unknown),0),
          COALESCE(sum(native_push_skipped),0),
          COALESCE(sum(sms_unavailable),0), COALESCE(sum(clicked_notices),0),
          COALESCE(sum(linked_orders),0)::bigint, COALESCE(sum(linked_net_revenue),0)::bigint,
          COALESCE(sum(linked_web_orders),0)::bigint, COALESCE(sum(linked_android_orders),0)::bigint,
          COALESCE(sum(linked_unknown_orders),0)::bigint,
          COALESCE(sum(promo_redemptions),0)::bigint, COALESCE(sum(recorded_promo_discount),0)::bigint
        FROM marketing_report_daily WHERE request_id=$1
        """,
        [request.id]
      ).rows

    [[returned_clients]] =
      Repo.query!(
        """
        SELECT count(DISTINCT client_id) FROM marketing_report_links WHERE request_id=$1
        """,
        [request.id]
      ).rows

    [[excluded]] =
      Repo.query!(
        """
        SELECT count(*) FROM marketing_exclusions e
        JOIN marketing_policies p ON p.id=e.policy_id
        WHERE e.policy_id=$1 AND e.inserted_at >= $2::date
          AND e.inserted_at < ($3::date + INTERVAL '1 day')
          AND ($4='all' OR p.reward_branch_id=NULLIF($4,'all')::uuid)
        """,
        [request.policy_id, request.from_on, request.to_on, request.branch_key]
      ).rows

    experiment = experiment_metrics(request)

    series =
      Repo.query!(
        """
        SELECT day, sum(issued)::bigint, sum(linked_orders)::bigint, sum(linked_net_revenue)::bigint
        FROM marketing_report_daily WHERE request_id=$1 GROUP BY day ORDER BY day
        """,
        [request.id]
      ).rows
      |> Enum.map(fn [day, day_issued, day_orders, day_revenue] ->
        %{
          day: Date.to_iso8601(day),
          issued: day_issued,
          linked_orders: day_orders,
          linked_net_revenue: day_revenue
        }
      end)

    data = %{
      issued: issued,
      excluded: excluded,
      experiment: experiment,
      in_app_available: in_app,
      push_provider_accepted: push_sent,
      push_unknown: push_unknown,
      push_skipped: push_skipped,
      native_push_provider_accepted: native_sent,
      native_push_unknown: native_unknown,
      native_push_skipped: native_skipped,
      sms_unavailable: sms_unavailable,
      clicked_notices: clicked,
      linked_orders: orders,
      linked_web_orders: web_orders,
      linked_android_orders: android_orders,
      linked_unknown_orders: unknown_orders,
      linked_net_revenue: revenue,
      returned_clients: returned_clients,
      bonus_points_issued: bonus,
      bonus_points_used: nil,
      bonus_cost: nil,
      promo_redemptions: promo_count,
      recorded_promo_discount: promo_discount,
      sms_cost: nil,
      delivered: nil,
      attribution: "observational_post_issue",
      attribution_window: "Each issue's stored issued_at through attribution_until",
      series: series
    }

    Repo.query!(
      """
      UPDATE marketing_report_requests SET status='ready', as_of=requested_at,
        data=$2::jsonb, updated_at=now() WHERE id=$1 AND status='pending'
      """,
      [request.id, Jason.encode!(data)]
    )
  end

  defp experiment_metrics(request) do
    rows =
      Repo.query!(
        """
        WITH cohort AS (
          SELECT a.id, a.client_id, a.cycle_order_id, a.arm, a.inserted_at,
            p.id AS policy_id, p.scope, p.attribution_days
          FROM marketing_experiment_assignments a
          JOIN marketing_policies p ON p.id=a.policy_id
          WHERE a.policy_id=$1 AND a.inserted_at >= $2::date
            AND a.inserted_at < ($3::date + INTERVAL '1 day')
            AND a.inserted_at <= $5
            AND ($4='all' OR p.reward_branch_id=NULLIF($4,'all')::uuid)
        ), matched AS (
          SELECT DISTINCT ON (o.id) a.id AS assignment_id, o.id AS order_id,
            GREATEST(0, o.total_amount - COALESCE((SELECT sum(r.amount)
              FROM order_refunds r WHERE r.order_id=o.id AND r.status='succeeded'),0))::bigint
              AS net_revenue
          FROM cohort a
          JOIN orders o ON o.client_id=a.client_id AND o.id<>a.cycle_order_id
            AND o.status='completed' AND o.deleted_at IS NULL
          JOIN order_transitions t ON t.order_id=o.id AND t.to='completed'
            AND t.reverted_at IS NULL
          WHERE t.inserted_at>a.inserted_at
            AND t.inserted_at<=a.inserted_at + a.attribution_days * INTERVAL '1 day'
            AND t.inserted_at<=$5
            AND (a.scope='franchise' OR EXISTS (
              SELECT 1 FROM #{Relations.link_sql(:marketing_policy_branches)} b
              WHERE b.policy_id=a.policy_id AND b.branch_id=o.branch_id))
          ORDER BY o.id, a.inserted_at, a.id
        )
        SELECT a.arm, count(DISTINCT a.client_id)::bigint,
          count(DISTINCT a.client_id) FILTER (WHERE m.order_id IS NOT NULL)::bigint,
          COALESCE(sum(m.net_revenue),0)::bigint
        FROM cohort a LEFT JOIN matched m ON m.assignment_id=a.id
        GROUP BY a.arm
        """,
        [
          request.policy_id,
          request.from_on,
          request.to_on,
          request.branch_key,
          request.requested_at
        ]
      ).rows

    arms =
      Map.new(rows, fn [arm, assigned, buyers, revenue] ->
        {arm, experiment_arm(assigned, buyers, revenue)}
      end)

    control = Map.get(arms, "control", experiment_arm(0, 0, 0))
    treatment = Map.get(arms, "treatment", experiment_arm(0, 0, 0))

    %{
      control: control,
      treatment: treatment,
      net_revenue_difference_per_assigned:
        if(control.assigned > 0 and treatment.assigned > 0,
          do: treatment.net_revenue_per_assigned - control.net_revenue_per_assigned
        ),
      uncertain: control.assigned < 100 or treatment.assigned < 100,
      small_sample_threshold_per_arm: 100,
      units: "kopecks"
    }
  end

  defp experiment_arm(assigned, buyers, revenue) do
    %{
      assigned: assigned,
      buyers: buyers,
      conversion_share: if(assigned > 0, do: Float.round(buyers / assigned, 4), else: nil),
      net_revenue: revenue,
      net_revenue_per_assigned: if(assigned > 0, do: round(revenue / assigned), else: nil)
    }
  end
end
