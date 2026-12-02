defmodule Delivest.Oms.Workers.StaleOrderWorkerTest do
  use Delivest.DataCase, async: true

  import Ecto.Query
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Oms.OrderTransition
  alias Delivest.Oms.Workers.StaleOrderWorker
  alias Delivest.Payments.Payment

  @now ~U[2026-10-20 12:00:00Z]
  @hours Map.new(~w(monday tuesday wednesday thursday friday saturday sunday), fn day ->
           {day, %{"open" => "10:00", "close" => "23:00", "enabled" => true}}
         end)

  setup do
    branch = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: "Europe/Moscow",
      working_hours: @hours
    })

    %{branch: branch}
  end

  defp order_at(branch, inserted_at, changes \\ []) do
    # Place the fixture during branch hours before moving it into the worker's fixed timeline.
    midday = DateTime.new!(Date.add(Date.utc_today(), 1), ~T[09:00:00], "Etc/UTC")
    snapshot = [inserted_at: inserted_at, business_date: ~D[2026-10-19], cook_by: nil]

    branch.id
    |> order_fixture(attrs: %{"cook_by" => DateTime.to_iso8601(midday)})
    |> Ecto.Changeset.change(Keyword.merge(snapshot, changes))
    |> Repo.update!()
  end

  test "cancels only expired unaccepted unpaid orders, once", %{branch: branch} do
    stale = order_at(branch, ~U[2026-10-19 10:00:00Z])
    accepted = order_at(branch, ~U[2026-10-19 10:00:00Z], status: :accepted)
    preparing = order_at(branch, ~U[2026-10-19 10:00:00Z], status: :preparing)
    ready = order_at(branch, ~U[2026-10-19 10:00:00Z], status: :ready)
    delivering = order_at(branch, ~U[2026-10-19 10:00:00Z], status: :delivering)
    future = order_at(branch, ~U[2026-10-19 10:00:00Z], cook_by: ~U[2026-10-21 09:00:00Z])
    processing = order_at(branch, ~U[2026-10-19 10:00:00Z], awaiting_payment: true)

    assert StaleOrderWorker.close_past_days(@now) == %{completed: 0, cancelled: 1}
    assert StaleOrderWorker.close_past_days(@now) == %{completed: 0, cancelled: 0}

    info = Repo.get_by!(BranchInfo, branch_id: branch.id)
    assert StaleOrderWorker.review_due?(preparing, info, @now)
    assert StaleOrderWorker.review_due?(delivering, info, @now)
    assert StaleOrderWorker.review_due?(processing, info, @now)
    refute StaleOrderWorker.review_due?(future, info, @now)

    assert %{status: :cancelled, cancel_reason: :not_confirmed} = Repo.reload!(stale)

    assert [%OrderTransition{reason: "Истёк срок принятия", source: :system}] =
             Repo.all(from(t in OrderTransition, where: t.order_id == ^stale.id))

    for order <- [accepted, preparing, ready, delivering, future, processing] do
      assert Repo.reload!(order).status == order.status
    end
  end

  test "uses each branch closing time and leaves a 24-hour branch for review", %{branch: branch} do
    early = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: early.id,
      timezone: "Asia/Yekaterinburg",
      working_hours: @hours
    })

    late_order = order_at(branch, ~U[2026-10-19 10:00:00Z])
    early_order = order_at(early, ~U[2026-10-19 10:00:00Z])

    assert StaleOrderWorker.close_past_days(~U[2026-10-19 19:59:00Z]) ==
             %{completed: 0, cancelled: 1}

    assert Repo.reload!(early_order).status == :cancelled
    assert Repo.reload!(late_order).status == :created

    info = Repo.get_by!(BranchInfo, branch_id: branch.id)

    Repo.update!(
      Ecto.Changeset.change(info,
        working_hours: %{"monday" => %{"open" => "00:00", "close" => "00:00", "enabled" => true}}
      )
    )

    assert StaleOrderWorker.close_past_days(@now) == %{completed: 0, cancelled: 0}
    assert Repo.reload!(late_order).status == :created
  end

  test "keeps an order with an active payment and CRM ownership", %{branch: branch} do
    paying = order_at(branch, ~U[2026-10-19 10:00:00Z])

    Repo.insert!(%Payment{
      order_id: paying.id,
      branch_id: branch.id,
      method: :online,
      amount: 100,
      status: :pending
    })

    crm =
      branch
      |> order_at(~U[2026-10-19 10:00:00Z])
      |> Delivest.Oms.Order.crm_changeset(%{provider: "frontpad", status: "sent"})
      |> Repo.update!()

    assert StaleOrderWorker.close_past_days(@now) == %{completed: 0, cancelled: 0}
    assert Repo.reload!(paying).status == :created
    assert Repo.reload!(crm).status == :created
  end
end
