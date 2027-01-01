defmodule Delivest.PaymentsTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Payments
  alias Delivest.Payments.Payment
  alias Delivest.Oms.Orders.StatusChange

  setup do
    %{branch: insert(:branch)}
  end

  defp operator(branch) do
    insert(:staff, role: build(:role, permissions: ["orders.update"]), branches: [branch])
    |> Repo.preload([:role, :branches])
  end

  test "a cash order expects the money and takes it on completion", %{branch: branch} do
    order =
      order_fixture(branch.id, price: 50_000, attrs: %{"cash_given" => "100000"})

    assert [%Payment{status: :pending, method: :cash, amount: 50_000, cash_given: 100_000}] =
             Payments.list(order.id)

    assert Payments.balance(order) == :unpaid

    staff = operator(branch)

    order =
      Enum.reduce([:accepted, :preparing, :ready, :completed], order, fn to, order ->
        {:ok, order} = StatusChange.run(order, to, {:staff, staff})
        order
      end)

    staff_id = staff.id

    assert [%Payment{status: :paid, paid_at: %DateTime{}, collected_by_id: ^staff_id}] =
             Payments.list(order.id)

    assert Payments.balance(order) == :paid
  end

  test "a cancelled order drops the expected payment", %{branch: branch} do
    order = order_fixture(branch.id, attrs: %{"payment_method" => "card_offline"})
    {:ok, order} = StatusChange.run(order, :cancelled, :system, attrs: %{cancel_reason: :other})

    assert [%Payment{status: :cancelled, method: :card}] = Payments.list(order.id)
    assert Payments.balance(order) == :unpaid
  end

  test "a refund is limited by what is left on the payment", %{branch: branch} do
    order = order_fixture(branch.id, price: 30_000)
    {:ok, order} = StatusChange.run(order, :completed, :system)
    [payment] = Payments.list(order.id)

    assert {:ok, _refund} = Payments.refund(payment, 10_000, %{reason: "cold"})
    assert {:error, :refund_too_large} = Payments.refund(payment, 25_000)
    assert Payments.balance(order) == :partially_paid

    assert {:ok, _refund} = Payments.refund(payment, 20_000)
    assert Payments.balance(order) == :refunded
  end

  test "refund keys return one economic result and allow separate partial refunds", %{
    branch: branch
  } do
    order = order_fixture(branch.id, price: 30_000)
    {:ok, order} = StatusChange.run(order, :completed, :system)
    [payment] = Payments.list(order.id)
    first_key = Ecto.UUID.generate()
    second_key = Ecto.UUID.generate()

    assert {:ok, first} = Payments.refund_once(payment, 10_000, first_key, %{reason: "cold"})

    assert {:ok, %{id: first_id}} =
             Payments.refund_once(payment, 10_000, first_key, %{reason: "cold"})

    assert first.id == first_id
    assert {:error, :refund_key_conflict} = Payments.refund_once(payment, 10_001, first_key)
    assert {:ok, second} = Payments.refund_once(payment, 20_000, second_key)
    refute first.id == second.id

    assert {:error, :refund_too_large} =
             Payments.refund_once(payment, 1, Ecto.UUID.generate())

    assert Payments.balance(order) == :refunded
  end

  test "fiscalization scopes payment IDs and leaves a repeat unchanged", %{branch: branch} do
    order = order_fixture(branch.id, price: 30_000)
    {:ok, order} = StatusChange.run(order, :completed, :system)
    [payment] = Payments.list(order.id)

    receipt = %{
      status: :done,
      kind: :sell,
      order_id: order.id,
      branch_id: branch.id,
      payment_ids: [payment.id]
    }

    assert {:error, :payment_receipt_mismatch} =
             Repo.transaction(fn ->
               Payments.mark_fiscalized(%{receipt | branch_id: Ecto.UUID.generate()})
             end)

    assert Repo.reload!(payment).fiscalized_by in [nil, :none]
    assert {:ok, {1, _}} = Repo.transaction(fn -> Payments.mark_fiscalized(receipt) end)
    assert {:ok, {0, _}} = Repo.transaction(fn -> Payments.mark_fiscalized(receipt) end)
    assert Repo.reload!(payment).fiscalized_by == :us
  end

  test "the balance follows the paid sum" do
    paid = fn amount -> %Payment{status: :paid, amount: amount, refunds: []} end

    assert Payments.balance(1000, []) == :unpaid
    assert Payments.balance(1000, [paid.(400)]) == :partially_paid
    assert Payments.balance(1000, [paid.(400), paid.(600)]) == :paid
    assert Payments.balance(1000, [paid.(1500)]) == :overpaid
    assert Payments.balance(1000, [%Payment{status: :pending, amount: 1000}]) == :unpaid
  end
end
