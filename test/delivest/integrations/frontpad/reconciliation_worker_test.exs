defmodule Delivest.Integrations.Frontpad.ReconciliationWorkerTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Events.Event
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.Frontpad.{ReconciliationWorker, Settings, StatusCodes}
  alias Delivest.Oms.Order
  alias Delivest.Payments.Payment

  @service_date ~D[2026-12-03]
  @closing ~U[2026-12-03 20:50:00Z]
  @overdue ~U[2026-12-03 14:30:00Z]

  setup do
    branch = insert(:branch, is_active: true)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: "Europe/Moscow",
      working_hours:
        Map.new(~w(monday tuesday wednesday thursday friday saturday sunday), fn day ->
          {day, %{"open" => "10:00", "close" => "23:50", "enabled" => true}}
        end),
      crm: %BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Settings{
          status_reconciliation: true,
          api_key: "test-#{branch.id}",
          statuses: %StatusCodes{preparing: "3", ready: "12", completed: "10", cancelled: "11"}
        }
      }
    })

    %{branch: branch}
  end

  test "completes an overdue order once without recording offline payment", %{branch: branch} do
    order = sent_order(branch)
    payment = Repo.get_by!(Payment, order_id: order.id)
    Req.Test.expect(Delivest.HTTP.Client, &Req.Test.json(&1, success("Выполнен")))

    assert :ok = check(order, "overdue", @overdue)
    assert :ok = check(order, "overdue", @overdue)

    assert %{status: :completed, crm: %{frontpad_overdue_checked_at: @overdue}} =
             Repo.reload!(order)

    assert Repo.reload!(payment).status == :pending

    event = Repo.get_by!(Event, aggregate_id: order.id, type: "order.status_changed")
    assert %{"to" => "completed", "settle_on_completion" => false} = event.payload

    payment
    |> Ecto.Changeset.change(
      method: :online,
      provider: "yookassa",
      status: :authorized,
      external_id: "authorized-after-check"
    )
    |> Repo.update!()

    assert :ok = Delivest.Payments.OrderSubscriber.handle(event)
    assert Repo.reload!(payment).status == :authorized
  end

  test "checks again at closing and cancels an order still in production", %{branch: branch} do
    order = sent_order(branch)
    Req.Test.expect(Delivest.HTTP.Client, 2, &Req.Test.json(&1, success("В производстве")))

    assert :ok = check(order, "overdue", @overdue)
    assert :ok = check(order, "overdue", @overdue)
    assert Repo.reload!(order).status == :accepted

    assert :ok = check(order, "closing", @closing)
    assert :ok = check(order, "closing", @closing)

    assert %{
             status: :cancelled,
             crm: %{frontpad_overdue_checked_at: @overdue, frontpad_closing_checked_at: @closing}
           } = Repo.reload!(order)
  end

  test "cancels a missing unpaid order only at closing", %{branch: branch} do
    order = sent_order(branch, :preparing)

    Req.Test.expect(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, %{"result" => "error", "error" => "invalid_order_id"})
    end)

    Req.Test.expect(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, %{"result" => "error", "status" => "invalid_order_id"})
    end)

    assert :ok = check(order, "overdue", @overdue)
    assert Repo.reload!(order).status == :preparing
    assert :ok = check(order, "closing", @closing)
    assert :ok = check(order, "closing", @closing)

    assert %{status: :cancelled, crm: %{frontpad_closing_checked_at: @closing}} =
             Repo.reload!(order)

    event = Repo.get_by!(Event, aggregate_id: order.id, type: "order.cancelled")
    assert event.actor["kind"] == "crm"
  end

  test "keeps paid, ready, and conflicting orders open on a missing response", %{branch: branch} do
    paid = sent_order(branch)
    ready = sent_order(branch, :ready)

    conflicting =
      branch |> sent_order() |> Order.crm_changeset(%{remote_status: "ready"}) |> Repo.update!()

    Payment
    |> Repo.get_by!(order_id: paid.id)
    |> Ecto.Changeset.change(method: :online, provider: "yookassa", status: :paid)
    |> Repo.update!()

    Req.Test.expect(Delivest.HTTP.Client, 3, fn conn ->
      Req.Test.json(conn, %{"result" => "error", "error" => "invalid_order_id"})
    end)

    for order <- [paid, ready, conflicting] do
      assert :ok = check(order, "closing", @closing)
      assert %{status: status, crm: %{alert: alert}} = Repo.reload!(order)
      assert status == order.status
      assert is_binary(alert)
      refute Repo.get_by(Event, aggregate_id: order.id, type: "order.cancelled")
    end
  end

  test "leaves a ready order and a paid order for review", %{branch: branch} do
    ready = sent_order(branch, :ready)
    paid = sent_order(branch)

    paid.id
    |> then(&Repo.get_by!(Payment, order_id: &1))
    |> Ecto.Changeset.change(status: :paid)
    |> Repo.update!()

    Req.Test.expect(Delivest.HTTP.Client, 2, &Req.Test.json(&1, success("В производстве")))

    assert :ok = check(ready, "closing", @closing)
    assert :ok = check(paid, "closing", @closing)
    assert Repo.reload!(ready).status == :ready
    assert %{status: :accepted, crm: %{alert: alert}} = Repo.reload!(paid)
    assert is_binary(alert)
  end

  test "leaves ambiguous and failed requests open", %{branch: branch} do
    unknown = sent_order(branch)
    failed = sent_order(branch)
    conflicting = sent_order(branch)
    unsupported = sent_order(branch)

    Req.Test.expect(Delivest.HTTP.Client, &Req.Test.json(&1, success("Особый статус")))
    Req.Test.expect(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :timeout))

    Req.Test.expect(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, Map.put(success("Выполнен"), "status_code", "3"))
    end)

    Req.Test.expect(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, %{"result" => "error", "error" => "invalid_method"})
    end)

    assert :ok = check(unknown, "closing", @closing)
    assert :ok = check(failed, "closing", @closing)
    assert :ok = check(conflicting, "closing", @closing)
    assert :ok = check(unsupported, "closing", @closing)

    for order <- [unknown, failed, conflicting, unsupported] do
      assert %{status: :accepted, crm: %{alert: alert, frontpad_closing_checked_at: @closing}} =
               Repo.reload!(order)

      assert is_binary(alert)
    end
  end

  test "does not cancel a ready or dispatched order on a conflicting response", %{branch: branch} do
    ready = sent_order(branch, :ready)
    delivering = sent_order(branch, :delivering)

    Req.Test.expect(Delivest.HTTP.Client, 2, &Req.Test.json(&1, success("Списан")))

    assert :ok = check(ready, "closing", @closing)
    assert :ok = check(delivering, "closing", @closing)
    assert Repo.reload!(ready).status == :ready
    assert Repo.reload!(delivering).status == :delivering
  end

  test "keeps a newer local status received during the Frontpad request", %{branch: branch} do
    order = sent_order(branch)

    Req.Test.expect(Delivest.HTTP.Client, fn conn ->
      order |> Ecto.Changeset.change(status: :ready) |> Repo.update!()
      Req.Test.json(conn, success("В производстве"))
    end)

    assert :ok = check(order, "closing", @closing)
    assert %{status: :ready, crm: %{frontpad_closing_checked_at: nil}} = Repo.reload!(order)
  end

  defp sent_order(branch, status \\ :accepted) do
    tomorrow = DateTime.new!(Date.add(Date.utc_today(), 1), ~T[10:00:00], "Etc/UTC")

    branch.id
    |> order_fixture(attrs: %{"cook_by" => DateTime.to_iso8601(tomorrow)})
    |> Ecto.Changeset.change(
      inserted_at: ~U[2026-12-03 13:15:00Z],
      cook_by: ~U[2026-12-03 14:00:00Z],
      business_date: @service_date,
      status: status,
      crm: %Order.CrmSync{
        provider: "frontpad",
        status: "sent",
        external_id: Integer.to_string(System.unique_integer([:positive]))
      }
    )
    |> Repo.update!()
  end

  defp check(order, mode, now),
    do: ReconciliationWorker.reconcile_due(%{"order_id" => order.id, "mode" => mode}, now)

  defp success(status), do: %{"result" => "success", "status" => status}
end
