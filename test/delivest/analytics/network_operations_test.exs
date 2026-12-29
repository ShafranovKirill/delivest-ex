defmodule Delivest.Analytics.NetworkOperationsTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.{Analytics.NetworkOperations, Repo}
  alias Delivest.Payments.{Payment, Refund}
  alias Delivest.Fiscal.Receipt
  alias Delivest.Oms.Order.AppliedPromotion
  alias Delivest.Loyalty.{Account, Entry}
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Features
  alias Delivest.Integrations.{Crm, Frontpad}

  setup do
    branch = insert(:branch, is_active: true)
    staff = insert(:staff, role: insert(:role, permissions: ["franchise.read"]))
    %{branch: branch, staff: Repo.preload(staff, [:role, :branches])}
  end

  test "paid cash and two successful partial refunds use their own event dates", %{
    branch: branch,
    staff: staff
  } do
    order = order_fixture(branch.id)

    payment =
      Repo.insert!(%Payment{
        order_id: order.id,
        branch_id: branch.id,
        method: :cash,
        amount: 100_000,
        status: :paid,
        paid_at: ~U[2026-11-22 10:00:00Z]
      })

    refunds =
      for amount <- [10_000, 15_000] do
        Repo.insert!(%Refund{
          payment_id: payment.id,
          order_id: order.id,
          amount: amount,
          status: :succeeded,
          refunded_at: ~U[2026-11-22 12:00:00Z]
        })
      end

    Repo.insert!(%Refund{
      payment_id: payment.id,
      order_id: order.id,
      amount: 3_000,
      status: :failed,
      refunded_at: ~U[2026-11-22 13:00:00Z]
    })

    assert {:ok, %{summary: %{paid: 100_000, refunded: 25_000, difference: 75_000}}} =
             NetworkOperations.read(staff, "money", {~D[2026-11-22], ~D[2026-11-22]})

    Enum.each(refunds, fn refund ->
      refund |> Ecto.Changeset.change(refunded_at: ~U[2026-11-23 12:00:00Z]) |> Repo.update!()
    end)

    assert {:ok, %{summary: %{paid: 100_000, refunded: 0, difference: 100_000}}} =
             NetworkOperations.read(staff, "money", {~D[2026-11-22], ~D[2026-11-22]})

    assert {:ok, %{summary: %{paid: 0, refunded: 25_000, difference: -25_000}}} =
             NetworkOperations.read(staff, "money", {~D[2026-11-23], ~D[2026-11-23]})
  end

  test "finance permission alone cannot read network operations", %{branch: branch} do
    staff = insert(:staff, role: insert(:role, permissions: ["finance.read", "statistics.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    staff = Repo.preload(staff, [:role, :branches])

    assert {:error, :forbidden} =
             NetworkOperations.read(staff, "money", {~D[2026-11-22], ~D[2026-11-22]})
  end

  test "registers paginate on the server and clamp the last page", %{branch: branch, staff: staff} do
    order = order_fixture(branch.id)

    for n <- 1..101 do
      Repo.insert!(%Payment{
        order_id: order.id,
        branch_id: branch.id,
        method: :card,
        amount: n,
        status: :paid,
        paid_at: ~U[2026-11-22 10:00:00Z]
      })
    end

    period = {~D[2026-11-22], ~D[2026-11-22]}

    assert {:ok, %{page: 1, pages: 6, total: 101, rows: rows}} =
             NetworkOperations.read(staff, "payments", period)

    assert length(rows) == 20

    assert {:ok, %{page: 6, rows: [_]}} =
             NetworkOperations.read(staff, "payments", period, %{"page" => "999"})

    assert {:ok, %{page: 2, pages: 2, rows: [_]}} =
             NetworkOperations.read(staff, "payments", period, %{
               "page_size" => "100",
               "page" => "2"
             })
  end

  test "money groups are paginated before rows are returned", %{branch: first, staff: staff} do
    branches = [first, insert(:branch), insert(:branch), insert(:branch)]
    methods = [:cash, :card, :online, :sbp, :certificate, :aggregator]

    for {branch, index} <- Enum.with_index(branches) do
      order = order_fixture(branch.id)

      for method <- Enum.take(methods, if(index == 3, do: 3, else: 6)) do
        Repo.insert!(%Payment{
          order_id: order.id,
          branch_id: branch.id,
          method: method,
          amount: 100,
          status: :paid,
          paid_at: ~U[2026-11-22 10:00:00Z]
        })
      end
    end

    period = {~D[2026-11-22], ~D[2026-11-22]}

    assert {:ok, %{summary: %{paid: 2_100}, total: 21, pages: 2, rows: rows}} =
             NetworkOperations.read(staff, "money", period)

    assert length(rows) == 20

    assert {:ok, %{page: 2, rows: [_]}} =
             NetworkOperations.read(staff, "money", period, %{"page" => "2"})
  end

  test "fiscal register and promotions use confirmed snapshots", %{branch: branch, staff: staff} do
    order = order_fixture(branch.id)
    promotion_id = Ecto.UUID.generate()

    applied = [
      %AppliedPromotion{promotion_id: promotion_id, name: "Before", discount: 100},
      %AppliedPromotion{promotion_id: promotion_id, name: "After", discount: 50},
      %AppliedPromotion{promotion_id: Ecto.UUID.generate(), name: "Another", discount: 200}
    ]

    order
    |> Ecto.Changeset.change(
      status: :completed,
      inserted_at: ~U[2026-11-22 10:00:00Z],
      promotions: applied
    )
    |> Repo.update!()

    cancelled = order_fixture(branch.id)

    cancelled
    |> Ecto.Changeset.change(
      status: :cancelled,
      inserted_at: ~U[2026-11-22 10:00:00Z],
      promotions: applied
    )
    |> Repo.update!()

    Repo.insert!(%Receipt{
      order_id: order.id,
      branch_id: branch.id,
      kind: :sell,
      provider: "us",
      amount: 10_000,
      status: :fail,
      error: "provider error",
      inserted_at: ~U[2026-11-22 10:00:00Z]
    })

    period = {~D[2026-11-22], ~D[2026-11-22]}

    assert {:ok, %{total: 1, rows: [%{status: :fail, error: "provider error"}]}} =
             NetworkOperations.read(staff, "receipts", period)

    assert {:ok, %{total: 2, rows: rows}} =
             NetworkOperations.read(staff, "promotions", period)

    assert Enum.sum(Enum.map(rows, & &1.discount)) == 350
    assert Enum.find(rows, &(&1.id == promotion_id)).uses == 1
  end

  test "unreliable money timestamps are not booked and branch filters do not narrow", %{
    branch: branch,
    staff: staff
  } do
    order = order_fixture(branch.id)

    payment =
      Repo.insert!(%Payment{
        order_id: order.id,
        branch_id: branch.id,
        method: :cash,
        amount: 10_000,
        status: :paid,
        paid_at: nil
      })

    Repo.insert!(%Refund{
      payment_id: payment.id,
      order_id: order.id,
      amount: 2_000,
      status: :succeeded,
      refunded_at: nil
    })

    assert {:ok,
            %{summary: %{paid: 0, refunded: 0}, gaps: %{payments: 1, refunds: 1}, state: :partial}} =
             NetworkOperations.read(staff, "money", {~D[2026-11-22], ~D[2026-11-22]}, %{
               "branch_id" => Ecto.UUID.generate()
             })
  end

  test "multiple payments count individually, cancellation is not a refund", %{
    branch: branch,
    staff: staff
  } do
    order = order_fixture(branch.id)
    order |> Ecto.Changeset.change(status: :cancelled) |> Repo.update!()

    for {method, amount} <- [cash: 4_000, card: 6_000] do
      Repo.insert!(%Payment{
        order_id: order.id,
        branch_id: branch.id,
        method: method,
        amount: amount,
        status: :paid,
        paid_at: ~U[2026-11-22 10:00:00Z]
      })
    end

    assert {:ok, %{summary: %{paid: 10_000, refunded: 0, difference: 10_000}, rows: rows}} =
             NetworkOperations.read(staff, "money", {~D[2026-11-22], ~D[2026-11-22]})

    assert length(rows) == 2
  end

  test "loyalty entries and shared accounts are counted once", %{branch: branch, staff: staff} do
    client = insert(:client)
    Repo.insert!(%Account{client_id: client.id, balance: 150})

    Repo.insert!(%Entry{
      client_id: client.id,
      branch_id: branch.id,
      kind: :accrual,
      amount: 200,
      inserted_at: ~U[2026-11-22 10:00:00Z]
    })

    Repo.insert!(%Entry{
      client_id: client.id,
      branch_id: branch.id,
      kind: :redeem,
      amount: -50,
      inserted_at: ~U[2026-11-22 11:00:00Z]
    })

    Repo.insert!(%Entry{
      client_id: client.id,
      branch_id: nil,
      kind: :adjust,
      amount: 25,
      inserted_at: ~U[2026-11-22 12:00:00Z]
    })

    assert {:ok, %{balance: 150, by_kind: %{accrual: 200, redeem: -50, adjust: 25}, total: 3}} =
             NetworkOperations.read(staff, "loyalty", {~D[2026-11-22], ~D[2026-11-22]})
  end

  test "network event day uses franchise zone and includes inactive branches", %{
    branch: branch,
    staff: staff
  } do
    far = insert(:branch, is_active: false)
    Repo.insert!(%BranchInfo{branch_id: far.id, timezone: "Asia/Vladivostok"})
    order1 = order_fixture(branch.id)
    order2 = order_fixture(far.id)

    Repo.insert!(%Payment{
      order_id: order1.id,
      branch_id: branch.id,
      method: :cash,
      amount: 10_000,
      status: :paid,
      paid_at: ~U[2026-11-21 20:59:59Z]
    })

    Repo.insert!(%Payment{
      order_id: order2.id,
      branch_id: far.id,
      method: :cash,
      amount: 20_000,
      status: :paid,
      paid_at: ~U[2026-11-21 21:00:00Z]
    })

    Repo.insert!(%Payment{
      order_id: order2.id,
      branch_id: far.id,
      method: :cash,
      amount: 30_000,
      status: :paid,
      paid_at: ~U[2026-11-22 21:00:00Z]
    })

    assert {:ok, %{summary: %{paid: 20_000}, rows: [%{branch_id: id}]}} =
             NetworkOperations.read(staff, "money", {~D[2026-11-22], ~D[2026-11-22]}, %{
               "branch_id" => branch.id,
               "branch_ids" => [branch.id]
             })

    assert id == far.id
  end

  test "optional promotion module reports disabled and partial coverage", %{
    branch: branch,
    staff: staff
  } do
    assert {:ok, _} = Features.configure("promotions", {:branch, branch.id}, false, actor: "test")
    period = {~D[2026-11-22], ~D[2026-11-22]}
    assert {:error, :disabled} = NetworkOperations.read(staff, "promotions", period)

    second = insert(:branch, is_active: true)

    assert {:ok,
            %{state: :partial, module_coverage: %{enabled_branches: 1, disabled_branches: 1}}} =
             NetworkOperations.read(staff, "promotions", period)

    assert second.id != branch.id
  end

  test "CRM owned loyalty is marked partial without inventing external balances", %{
    branch: branch,
    staff: staff
  } do
    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %Crm.BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Frontpad.Settings{api_key: "test", webhook_token: "test-#{branch.id}"}
      }
    })

    assert {:ok,
            %{loyalty_source: :internal_ledger, external_loyalty_branches: 1, state: :partial}} =
             NetworkOperations.read(staff, "loyalty", {~D[2026-11-22], ~D[2026-11-22]})
  end
end
