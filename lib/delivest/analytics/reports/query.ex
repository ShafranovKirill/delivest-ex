defmodule Delivest.Analytics.Reports.Query do
  @moduledoc "SQL-only reads of published buckets; a request never loads all dimension rows."
  alias Delivest.Repo

  @page_size 50
  @metrics ~w(sessions created converted_sessions completed_sessions paid_online_sessions
    unlinked_orders_created_day awaiting_payment cash_method completed cancelled
    authorized_receipts clicks first_source_clients revenue refunded authorized_orders
    unknown_identity_orders)
  @sums Enum.map_join(@metrics, ",\n", fn metric ->
          "COALESCE(sum((r.counts->>'#{metric}')::bigint),0)::bigint AS #{metric}"
        end)

  @total_metrics ~w(created completed cancelled revenue refunded sessions clicks first_source_clients unknown_identity_orders)
  @total_sums Enum.map_join(@total_metrics, ",\n", fn
                "sessions" ->
                  "COALESCE(sum(sessions) FILTER (WHERE dimension='stage' AND key='session_started'),0)::bigint"

                metric ->
                  "COALESCE(sum(#{metric}),0)::bigint"
              end)
  @summary_size 1 + length(@total_metrics)

  def page_size, do: @page_size

  def current_period?(ids, to, now \\ DateTime.utc_now(), zone \\ nil)

  def current_period?([], _to, _now, _zone), do: false

  def current_period?(ids, to, now, zone) do
    ids = Enum.map(ids, &Ecto.UUID.dump!/1)

    [[current?]] =
      Repo.query!(
        """
        SELECT EXISTS (
          SELECT 1 FROM unnest($1::uuid[]) b(id)
          LEFT JOIN branch_info bi ON bi.branch_id=b.id
          WHERE $2::date >= ($3::timestamptz AT TIME ZONE
            COALESCE($4::text,bi.timezone,(SELECT timezone FROM franchise_settings LIMIT 1),'Europe/Moscow'))::date
        )
        """,
        [ids, to, now, zone]
      ).rows

    current?
  end

  def schedule_health([], _kind), do: {:ok, %{state: :queued, last_success_at: nil}}

  def schedule_health(ids, kind) do
    ids = Enum.map(ids, &Ecto.UUID.dump!/1)

    [[checked, errors, missing, overdue]] =
      Repo.query!(
        """
        SELECT min(s.last_success_at),
          COALESCE(bool_or(s.last_error_at IS NOT NULL AND
            (s.last_success_at IS NULL OR s.last_error_at>s.last_success_at)),false),
          count(*) FILTER (WHERE s.id IS NULL OR s.last_success_at IS NULL)::bigint,
          COALESCE(bool_or(s.next_at < timezone('UTC',now()) AND NOT s.running),false)
        FROM unnest($1::uuid[]) b(id)
        LEFT JOIN background_schedules s ON s.scope_key='branch:' || b.id::text AND s.kind=$2
        """,
        [ids, kind]
      ).rows

    state =
      cond do
        errors -> :error
        missing > 0 or overdue -> :queued
        true -> :ready
      end

    {:ok, %{state: state, last_success_at: utc(checked)}}
  end

  def read(feature, ids, from, to, tab, filters, page, visibility \\ nil)

  def read(_feature, [], _from, _to, _tab, _filters, _page, _visibility), do: empty()

  def read(feature, ids, from, to, tab, filters, page, visibility) do
    ids = Enum.map(ids, &Ecto.UUID.dump!/1)
    dimension = dimension(tab)
    key = key_filter(tab, filters)

    args = [
      feature,
      ids,
      from,
      to,
      dimension,
      key,
      if(visibility, do: Jason.encode!(visibility), else: nil)
    ]

    customer_stats = customer_stats(feature, ids, from, to, tab, filters, visibility)
    {rows, total_rows, totals} = page_and_totals(args, page)

    %{
      rows: rows,
      total_rows: total_rows,
      totals: totals,
      coverage: coverage(feature, ids, from, to),
      branch_rows: branch_rows(feature, ids, from, to, tab, filters, page, visibility),
      branch_total: branch_total(feature, ids, from, to, tab, filters, visibility),
      verified_buyers: customer_stats.verified_buyers,
      repeat_buyers: customer_stats.repeat_buyers,
      retention: customer_stats.retention
    }
  end

  defp empty do
    %{
      rows: [],
      total_rows: 0,
      totals: %{},
      coverage: %{days: 0, complete_days: 0, partial_days: 0, asof: nil, dirty: false},
      branch_rows: [],
      branch_total: 0,
      verified_buyers: nil,
      repeat_buyers: nil,
      retention: nil
    }
  end

  defp dimension("funnel"), do: nil
  defp dimension("sources"), do: "link"
  defp dimension(_), do: "channel"

  defp key_filter("sources", %{"link_id" => key}) when is_binary(key) and key != "", do: key

  defp key_filter(tab, %{"channel" => key}) when tab != "funnel" and is_binary(key) and key != "",
    do: key

  defp key_filter(_, _), do: nil

  @visible_rows """
  WITH visible_rows AS (
    SELECT s.snapshot_id,s.branch_id,s.feature,s.day,r.family,
      CASE WHEN $7::text::jsonb IS NOT NULL AND r.dimension LIKE 'customer:%'
        AND NOT COALESCE(($7::text::jsonb -> s.branch_id::text) ? split_part(r.dimension,':',2),false)
        THEN 'customer:other' ELSE r.dimension END dimension,
      CASE WHEN $7::text::jsonb IS NOT NULL AND r.dimension IN ('channel','source')
        AND NOT COALESCE(($7::text::jsonb -> s.branch_id::text) ? r.key,false)
        THEN 'other' ELSE r.key END key,
      r.counts
    FROM analytics_report_states s JOIN analytics_report_rows r ON r.snapshot_id=s.snapshot_id
    WHERE s.feature=$1 AND s.branch_id=ANY($2::uuid[]) AND s.day BETWEEN $3 AND $4
  )
  """

  @doc """
  Funnel conversion uses the same visible row projection as the ordinary
  report, but refuses pre-version and previous feature-generation snapshots.
  Source visibility remains the shared projection's responsibility; channel
  filters do not apply to the funnel's session-source classification.
  """
  def funnel_aggregate(ids, from, to, visibility, feature \\ "analytics_funnel")

  def funnel_aggregate([], _from, _to, _visibility, _feature), do: %{legacy_days: 0, rows: []}

  def funnel_aggregate(ids, from, to, visibility, feature) do
    args = [
      feature,
      Enum.map(ids, &Ecto.UUID.dump!/1),
      from,
      to,
      nil,
      nil,
      if(visibility, do: Jason.encode!(visibility), else: nil),
      base_feature(feature)
    ]

    scoped = """
    , snapshots AS (
      SELECT DISTINCT r.snapshot_id,r.branch_id,r.day,
        p.franchise_generation=parent.generation AND
          p.branch_generation=child.generation AND parent.enabled AND child.enabled AS current_generation
      FROM visible_rows r
      JOIN analytics_report_snapshots p ON p.id=r.snapshot_id
      LEFT JOIN feature_gates parent ON parent.feature=$8 AND parent.scope_key='franchise'
      LEFT JOIN feature_gates child ON child.feature=$8
        AND child.scope_key='branch:'||r.branch_id::text
      WHERE $5::text IS NULL AND $6::text IS NULL
    ), versioned AS (
      SELECT s.snapshot_id FROM snapshots s
      WHERE s.current_generation AND EXISTS (
        SELECT 1 FROM visible_rows r
        WHERE r.snapshot_id=s.snapshot_id AND r.dimension='stage'
          AND r.key='session_started' AND r.counts->>'algorithm_version'='2'
      )
    )
    """

    [[legacy_days]] =
      Repo.query!(
        @visible_rows <>
          scoped <>
          """
          SELECT count(*)::bigint FROM snapshots s
          WHERE NOT EXISTS (SELECT 1 FROM versioned v WHERE v.snapshot_id=s.snapshot_id)
          """,
        args
      ).rows

    rows =
      Repo.query!(
        @visible_rows <>
          scoped <>
          """
          SELECT r.dimension,r.key,
            COALESCE(sum((r.counts->>'sessions')::bigint),0)::bigint,
            COALESCE(sum((r.counts->>'direct_product_entry')::bigint),0)::bigint,
            COALESCE(sum((r.counts->>'quick_add_entry')::bigint),0)::bigint,
            COALESCE(sum((r.counts->>'checkout_without_cart_event')::bigint),0)::bigint,
            COALESCE(sum((r.counts->>'checkout_out_of_order')::bigint),0)::bigint,
            COALESCE(sum((r.counts->>'linked_order_without_checkout')::bigint),0)::bigint,
            COALESCE(sum((r.counts->>'linked_order_before_checkout')::bigint),0)::bigint
          FROM visible_rows r JOIN versioned v ON v.snapshot_id=r.snapshot_id
          WHERE r.dimension IN ('stage','coverage')
          GROUP BY r.dimension,r.key
          """,
        args
      ).rows

    %{legacy_days: legacy_days, rows: rows}
  end

  defp page_and_totals(args, page) do
    # Keep one summary row even when the requested page is empty.
    result =
      Repo.query!(
        @visible_rows <>
          """
          , grouped AS MATERIALIZED (
            SELECT r.family,r.dimension,r.key,#{@sums}
            FROM visible_rows r
            WHERE ($5::text IS NULL OR r.dimension=$5)
              AND ($6::text IS NULL OR r.key=$6)
            GROUP BY r.family,r.dimension,r.key
          )
          SELECT summary.*, page.*
          FROM (
            SELECT count(*)::bigint, #{@total_sums}
            FROM grouped
          ) summary
          LEFT JOIN LATERAL (
            SELECT * FROM grouped
            ORDER BY dimension,key,family LIMIT #{@page_size} OFFSET $8
          ) page ON TRUE
          ORDER BY page.dimension,page.key,page.family
          """,
        args ++ [(page - 1) * @page_size]
      ).rows

    [total_rows | totals] = Enum.take(hd(result), @summary_size)

    rows =
      Enum.flat_map(result, fn row ->
        case Enum.drop(row, @summary_size) do
          [nil | _] ->
            []

          [family, dimension, key | counts] ->
            [
              %{
                family: family,
                dimension: dimension,
                key: key,
                counts: Map.new(Enum.zip(@metrics, counts))
              }
            ]
        end
      end)

    {rows, total_rows, Map.new(Enum.zip(@total_metrics, totals))}
  end

  defp coverage(feature, ids, from, to) do
    [[days, partial_days, asof, dirty]] =
      Repo.query!(
        """
        WITH buckets AS (
          SELECT s.revision,s.source_asof,p.revision published_revision,s.branch_id,s.day,
            ((s.day::timestamp AT TIME ZONE
              COALESCE($5::text,bi.timezone,(SELECT timezone FROM franchise_settings LIMIT 1),'Europe/Moscow'))
              AT TIME ZONE 'UTC') start_at,
            (((s.day+1)::timestamp AT TIME ZONE
              COALESCE($5::text,bi.timezone,(SELECT timezone FROM franchise_settings LIMIT 1),'Europe/Moscow'))
              AT TIME ZONE 'UTC') end_at
          FROM analytics_report_states s
          JOIN analytics_report_snapshots p ON p.id=s.snapshot_id
          LEFT JOIN branch_info bi ON bi.branch_id=s.branch_id
          WHERE s.feature=$1 AND s.branch_id=ANY($2::uuid[]) AND s.day BETWEEN $3 AND $4
        )
        SELECT count(*)::bigint,
          count(*) FILTER (WHERE
            parent.enabled IS DISTINCT FROM true OR branch.enabled IS DISTINCT FROM true OR
            EXISTS (SELECT 1 FROM feature_audits a WHERE a.feature=$6
              AND a.scope_key IN ('franchise','branch:'||b.branch_id::text)
              AND a.inserted_at > b.start_at AND a.inserted_at < b.end_at)
          )::bigint,
          min(b.source_asof),COALESCE(bool_or(b.revision>b.published_revision),false)
        FROM buckets b
        LEFT JOIN LATERAL (
          SELECT a.enabled FROM feature_audits a
          WHERE a.feature=$6 AND a.scope_key='franchise' AND a.inserted_at < b.end_at
          ORDER BY a.inserted_at DESC,a.id DESC LIMIT 1
        ) parent ON true
        LEFT JOIN LATERAL (
          SELECT a.enabled FROM feature_audits a
          WHERE a.feature=$6 AND a.scope_key='branch:'||b.branch_id::text
            AND a.inserted_at < b.end_at
          ORDER BY a.inserted_at DESC,a.id DESC LIMIT 1
        ) branch ON true
        """,
        [feature, ids, from, to, network_zone(feature), base_feature(feature)]
      ).rows

    %{
      days: days,
      complete_days: days - partial_days,
      partial_days: partial_days,
      asof: utc(asof),
      dirty: dirty
    }
  end

  defp branch_rows(_feature, _ids, _from, _to, tab, _filters, _page, _visibility)
       when tab != "franchise",
       do: []

  defp branch_rows(feature, ids, from, to, _tab, filters, _page, visibility) do
    channel = key_filter("franchise", filters)

    Repo.query!(
      @visible_rows <>
        """
        SELECT b.id::text,
          COALESCE(sum((r.counts->>'created')::bigint),0)::bigint,
          COALESCE(sum((r.counts->>'completed')::bigint),0)::bigint,
          COALESCE(sum((r.counts->>'cancelled')::bigint),0)::bigint,
          COALESCE(sum((r.counts->>'revenue')::bigint),0)::bigint,
          COALESCE(sum((r.counts->>'unknown_identity_orders')::bigint),0)::bigint,
          COALESCE(max(c.published_days),0)::bigint
        FROM unnest($2::uuid[]) AS b(id)
        LEFT JOIN visible_rows r ON r.branch_id=b.id AND r.dimension=$5
          AND ($6::text IS NULL OR r.key=$6)
        LEFT JOIN (
          SELECT s.branch_id,count(*)::bigint published_days FROM analytics_report_states s
          WHERE s.feature=$1 AND s.branch_id=ANY($2::uuid[]) AND s.day BETWEEN $3 AND $4
            AND s.snapshot_id IS NOT NULL
          GROUP BY s.branch_id
        ) c ON c.branch_id=b.id
        GROUP BY b.id ORDER BY b.id
        """,
      [
        feature,
        ids,
        from,
        to,
        "channel",
        channel,
        if(visibility, do: Jason.encode!(visibility), else: nil)
      ]
    ).rows
    |> Enum.map(fn [
                     id,
                     created,
                     completed,
                     cancelled,
                     revenue,
                     unknown_identity_orders,
                     published_days
                   ] ->
      %{
        branch_id: id,
        available?: published_days > 0,
        published_days: published_days,
        counts:
          if(published_days > 0,
            do: %{
              "created" => created,
              "completed" => completed,
              "cancelled" => cancelled,
              "revenue" => revenue,
              "unknown_identity_orders" => unknown_identity_orders
            },
            else: nil
          )
      }
    end)
  end

  defp branch_total(_feature, _ids, _from, _to, tab, _filters, _visibility)
       when tab != "franchise", do: 0

  defp branch_total(feature, ids, from, to, _tab, filters, visibility) do
    channel = key_filter("franchise", filters)

    [[count]] =
      Repo.query!(
        @visible_rows <>
          """
          SELECT count(DISTINCT r.branch_id)::bigint FROM visible_rows r
          WHERE ($5::text IS NULL OR r.dimension=$5)
            AND ($6::text IS NULL OR r.key=$6)
          """,
        [
          feature,
          ids,
          from,
          to,
          "channel",
          channel,
          if(visibility, do: Jason.encode!(visibility), else: nil)
        ]
      ).rows

    count
  end

  defp customer_stats(_feature, _ids, _from, _to, tab, _filters, _visibility)
       when tab not in ["customers", "franchise"],
       do: %{verified_buyers: nil, repeat_buyers: nil, retention: nil}

  defp customer_stats(feature, ids, from, to, _tab, filters, visibility) do
    channel = Map.get(filters, "channel")
    dimension = if is_binary(channel) and channel != "", do: "customer:" <> channel, else: nil
    days = Date.diff(to, from) + 1
    previous_from = Date.add(from, -days)
    previous_to = Date.add(from, -1)

    [[unique, repeat, returning, prior]] =
      Repo.query!(
        """
        WITH buyers AS (
          SELECT r.key,
            sum((r.counts->>'orders')::bigint) FILTER (WHERE s.day BETWEEN $2 AND $3) current_orders,
            sum((r.counts->>'orders')::bigint) FILTER (WHERE s.day BETWEEN $4 AND $5) prior_orders
          FROM analytics_report_states s JOIN analytics_report_rows r ON r.snapshot_id=s.snapshot_id
          WHERE s.feature=$8 AND s.branch_id=ANY($1::uuid[])
            AND s.day BETWEEN $4 AND $3 AND r.dimension LIKE 'customer:%'
            AND ($6::text IS NULL OR (r.dimension=$6 AND
              ($7::text::jsonb IS NULL OR COALESCE(($7::text::jsonb -> s.branch_id::text) ? split_part(r.dimension,':',2),false))))
          GROUP BY r.key
        )
        SELECT count(*) FILTER (WHERE current_orders>0)::bigint,
          count(*) FILTER (WHERE current_orders>1)::bigint,
          count(*) FILTER (WHERE current_orders>0 AND prior_orders>0)::bigint,
          count(*) FILTER (WHERE prior_orders>0)::bigint
        FROM buyers
        """,
        [
          ids,
          from,
          to,
          previous_from,
          previous_to,
          dimension,
          if(visibility, do: Jason.encode!(visibility), else: nil),
          feature
        ]
      ).rows

    current_coverage = coverage(feature, ids, from, to).complete_days
    prior_coverage = coverage(feature, ids, previous_from, previous_to).complete_days
    expected = length(ids) * days

    retention =
      if current_coverage == expected and prior_coverage == expected and prior > 0,
        do: Float.round(100 * returning / prior, 1),
        else: nil

    %{verified_buyers: unique, repeat_buyers: repeat, retention: retention}
  end

  defp utc(%NaiveDateTime{} = value), do: DateTime.from_naive!(value, "Etc/UTC")
  defp utc(value), do: value

  defp base_feature(feature), do: feature |> String.split("@network:", parts: 2) |> hd()

  defp network_zone(feature) do
    case String.split(feature, "@network:", parts: 2) do
      [_base, zone] -> zone
      _ -> nil
    end
  end
end
