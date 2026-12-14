defmodule Delivest.Integrations.Frontpad.ReconciliationSchedulerTest do
  use Delivest.DataCase, async: true

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.Frontpad.{ReconciliationScheduler, Settings}
  alias Delivest.Oms.Order
  alias Delivest.Oms.Order.CrmSync

  @branch_id "1ee04ff4-9029-4bf3-b467-3e4912bed51c"
  @hours %{"monday" => %{"enabled" => true, "open" => "10:00", "close" => "23:00"}}

  test "overdue starts thirty minutes after the order deadline" do
    order = order()
    info = info()

    refute due?(order, info, "overdue", ~U[2026-10-19 09:29:59Z])
    assert due?(order, info, "overdue", ~U[2026-10-19 09:30:00Z])

    refute due?(
             %{order | cook_by: ~U[2026-10-19 10:00:00Z]},
             info,
             "overdue",
             ~U[2026-10-19 09:30:00Z]
           )
  end

  test "closing takes priority and a completed closing check suppresses overdue" do
    order = order()
    info = info()

    assert due?(order, info, "closing", ~U[2026-10-19 20:00:00Z])
    refute due?(order, info, "overdue", ~U[2026-10-19 20:00:00Z])
    refute due?(order, info, "closing", ~U[2026-10-20 20:00:01Z])

    checked = %{order | crm: %{order.crm | frontpad_closing_checked_at: ~U[2026-10-19 20:00:00Z]}}
    refute due?(checked, info, "overdue", ~U[2026-10-20 08:00:00Z])
    refute due?(checked, info, "closing", ~U[2026-10-20 08:00:00Z])
  end

  test "special hours override normal closing and overnight close uses the next date" do
    order = order()
    info = info()

    special = %{
      info
      | special_hours: %{
          "2026-10-19" => %{"enabled" => true, "open" => "10:00", "close" => "18:00"}
        }
    }

    refute due?(order, special, "closing", ~U[2026-10-19 14:59:59Z])
    assert due?(order, special, "closing", ~U[2026-10-19 15:00:00Z])

    overnight = %{
      info
      | working_hours: %{"monday" => %{"enabled" => true, "open" => "20:00", "close" => "02:00"}}
    }

    refute due?(order, overnight, "closing", ~U[2026-10-19 22:59:59Z])
    assert due?(order, overnight, "closing", ~U[2026-10-19 23:00:00Z])
  end

  test "disabled setting and a 24-hour schedule do not close orders" do
    order = order()
    info = info()

    disabled = %{
      info
      | crm: %{info.crm | frontpad: %{info.crm.frontpad | status_reconciliation: false}}
    }

    all_day = %{
      info
      | working_hours: %{"monday" => %{"enabled" => true, "open" => "00:00", "close" => "00:00"}}
    }

    refute due?(order, disabled, "overdue", ~U[2026-10-19 10:00:00Z])
    refute due?(order, all_day, "closing", ~U[2026-10-19 20:00:00Z])
    assert due?(order, all_day, "overdue", ~U[2026-10-19 10:00:00Z])
  end

  test "old unchecked orders age out while a future scheduled order stays eligible" do
    all_day = %{info() | working_hours: %{}}
    old = %{order() | inserted_at: ~U[2026-10-10 08:00:00Z]}

    refute due?(old, all_day, "overdue", ~U[2026-10-19 10:00:00Z])

    scheduled = %{old | cook_by: ~U[2026-10-19 08:00:00Z]}
    assert due?(scheduled, all_day, "overdue", ~U[2026-10-19 09:00:00Z])
  end

  defp due?(order, info, mode, now), do: ReconciliationScheduler.due?(order, info, mode, now, 60)

  defp order do
    %Order{
      branch_id: @branch_id,
      status: :accepted,
      fulfillment_type: :delivery,
      business_date: ~D[2026-10-19],
      inserted_at: ~U[2026-10-19 08:00:00Z],
      crm: %CrmSync{provider: "frontpad", status: "sent", external_id: "123"}
    }
  end

  defp info do
    %BranchInfo{
      branch_id: @branch_id,
      timezone: "Europe/Moscow",
      working_hours: @hours,
      crm: %BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Settings{api_key: "test", status_reconciliation: true}
      }
    }
  end
end
