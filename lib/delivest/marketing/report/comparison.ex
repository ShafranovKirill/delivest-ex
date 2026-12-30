defmodule Delivest.Marketing.Report.Comparison do
  @moduledoc false
  alias Delivest.{Background, Repo}
  @page 50

  def process_comparison(comparison, context) do
    page =
      Repo.query!(
        """
        SELECT DISTINCT ON (l.order_id) l.order_id,l.client_id,l.branch_id,l.issue_day,l.net_revenue
        FROM marketing_report_links l
        WHERE l.request_id=ANY($1::uuid[])
          AND ($2::uuid IS NULL OR l.order_id>$2::uuid)
        ORDER BY l.order_id,l.issue_day,l.request_id LIMIT $3
        """,
        [comparison.member_ids, comparison.cursor_id, @page + 1]
      ).rows

    rows = Enum.take(page, @page)
    done = length(page) <= @page
    last = List.last(rows)

    case Background.publish(context, fn ->
           members_current? = comparison_members_current?(comparison)

           locked =
             Repo.query!(
               """
               SELECT status,cursor_order_id,requested_at FROM marketing_report_comparisons
               WHERE id=$1 FOR UPDATE
               """,
               [comparison.id]
             ).rows

           [status, cursor_id, requested_at] =
             case locked do
               [row] -> row
               [] -> Repo.rollback(:stale)
             end

           if status != "pending" or cursor_id != comparison.cursor_id or
                requested_at != comparison.requested_at,
              do: Repo.rollback(:stale)

           if members_current? do
             stage_comparison_rows(comparison.id, rows)

             if done do
               publish_comparison(comparison)
             else
               Repo.query!(
                 """
                 UPDATE marketing_report_comparisons SET cursor_order_id=$2,updated_at=now()
                 WHERE id=$1
                 """,
                 [comparison.id, hd(last)]
               )
             end
           else
             Repo.query!(
               "UPDATE marketing_report_comparisons SET status='stale',updated_at=now() WHERE id=$1",
               [comparison.id]
             )
           end
         end) do
      {:ok, _} -> :ok
      {:error, :stale} -> :ok
      {:error, :disabled} -> {:error, :disabled}
      error -> error
    end
  end

  def comparison_members_current?(comparison) do
    rows =
      Repo.query!(
        """
        SELECT id,status,phase,as_of FROM marketing_report_requests
        WHERE id=ANY($1::uuid[]) ORDER BY id FOR SHARE
        """,
        [comparison.member_ids]
      ).rows

    length(rows) == length(comparison.member_ids) and
      Enum.all?(rows, fn [id, status, phase, as_of] ->
        status == "ready" and phase == "orders" and
          comparison.member_as_of[Ecto.UUID.load!(id)] ==
            DateTime.to_iso8601(DateTime.from_naive!(as_of, "Etc/UTC"))
      end)
  end

  defp stage_comparison_rows(_comparison_id, []), do: :ok

  defp stage_comparison_rows(comparison_id, rows) do
    clients =
      rows
      |> Enum.map(fn [_order_id, client_id | _] ->
        %{comparison_id: comparison_id, client_id: client_id}
      end)
      |> Enum.uniq()

    Repo.insert_all("marketing_report_comparison_clients", clients,
      on_conflict: :nothing,
      conflict_target: [:comparison_id, :client_id]
    )

    rows
    |> Enum.group_by(fn [_order_id, _client_id, branch_id, day, _net] -> {day, branch_id} end)
    |> Enum.each(fn {{day, branch_id}, group} ->
      revenue = Enum.reduce(group, 0, fn [_, _, _, _, net], sum -> sum + net end)

      Repo.query!(
        """
        INSERT INTO marketing_report_comparison_daily
          (comparison_id,day,branch_id,linked_orders,linked_net_revenue)
        VALUES ($1,$2,$3,$4,$5)
        ON CONFLICT (comparison_id,day,branch_id) DO UPDATE SET
          linked_orders=marketing_report_comparison_daily.linked_orders+EXCLUDED.linked_orders,
          linked_net_revenue=marketing_report_comparison_daily.linked_net_revenue+EXCLUDED.linked_net_revenue
        """,
        [comparison_id, day, branch_id, length(group), revenue]
      )
    end)
  end

  defp publish_comparison(comparison) do
    [[orders, revenue]] =
      Repo.query!(
        """
        SELECT COALESCE(sum(linked_orders),0)::bigint,
          COALESCE(sum(linked_net_revenue),0)::bigint
        FROM marketing_report_comparison_daily WHERE comparison_id=$1
        """,
        [comparison.id]
      ).rows

    [[clients]] =
      Repo.query!(
        """
        SELECT count(*) FROM marketing_report_comparison_clients WHERE comparison_id=$1
        """,
        [comparison.id]
      ).rows

    series =
      Repo.query!(
        """
        SELECT day,sum(linked_orders)::bigint,sum(linked_net_revenue)::bigint
        FROM marketing_report_comparison_daily WHERE comparison_id=$1
        GROUP BY day ORDER BY day
        """,
        [comparison.id]
      ).rows
      |> Enum.map(fn [day, count, net] ->
        %{day: Date.to_iso8601(day), linked_orders: count, linked_net_revenue: net}
      end)

    branch_rows =
      Repo.query!(
        """
        SELECT branch_id,sum(linked_orders)::bigint,sum(linked_net_revenue)::bigint
        FROM marketing_report_comparison_daily WHERE comparison_id=$1
        GROUP BY branch_id ORDER BY branch_id LIMIT 101
        """,
        [comparison.id]
      ).rows

    branches =
      branch_rows
      |> Enum.take(100)
      |> Enum.map(fn [id, count, net] ->
        %{branch_id: Ecto.UUID.load!(id), linked_orders: count, linked_net_revenue: net}
      end)

    data = %{
      linked_orders: orders,
      linked_net_revenue: revenue,
      returned_clients: clients,
      series: series,
      return_branches: branches,
      branches_truncated: length(branch_rows) > 100,
      attribution: "observational_post_issue",
      overlap: "orders counted once across policies",
      member_as_of: comparison.member_as_of
    }

    Repo.query!(
      """
      UPDATE marketing_report_comparisons SET status='ready',as_of=now(),data=$2::jsonb,
        updated_at=now() WHERE id=$1 AND status='pending'
      """,
      [comparison.id, Jason.encode!(data)]
    )
  end
end
