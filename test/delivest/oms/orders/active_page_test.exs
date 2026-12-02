defmodule Delivest.Oms.Orders.ActivePageTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Oms.Orders

  test "guest active pages include old orders across branches and stable equal timestamps" do
    branch_a = insert(:branch, is_active: true)
    branch_b = insert(:branch, is_active: true)
    session = Ecto.UUID.generate()
    old = ~U[2026-10-19 10:00:00Z]

    orders =
      for branch <- [branch_a, branch_b, branch_a] do
        branch.id
        |> order_fixture()
        |> Ecto.Changeset.change(
          session_id: session,
          guest_session_access: true,
          inserted_at: old
        )
        |> Repo.update!()
      end

    first = Orders.list_active_orders_page(session, nil, 2, nil)
    second = Orders.list_active_orders_page(session, nil, 2, first.next_cursor)

    assert first.next_cursor
    assert second.next_cursor == nil

    assert Enum.sort(Enum.map(first.orders ++ second.orders, & &1.id)) ==
             Enum.sort(Enum.map(orders, & &1.id))

    assert length(Orders.list_active_orders(session)) == 0
  end

  test "staff queue is scoped to allowed branches and excludes finished orders" do
    allowed = insert(:branch, is_active: true)
    other = insert(:branch, is_active: true)
    included = order_fixture(allowed.id)
    excluded = order_fixture(other.id)

    finished =
      order_fixture(allowed.id) |> Ecto.Changeset.change(status: :completed) |> Repo.update!()

    page = Orders.list_active_queue_page([allowed.id], 25, nil)
    assert Enum.map(page.orders, & &1.id) == [included.id]
    refute excluded.id in Enum.map(page.orders, & &1.id)
    refute finished.id in Enum.map(page.orders, & &1.id)
  end
end
