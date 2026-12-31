defmodule DelivestWeb.Staff.ClientLive.ShowTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Oms.{Carts, Order}
  alias Delivest.Repo

  setup %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    %{conn: conn, branch: branch}
  end

  test "client card shows totals and the order history", %{conn: conn, branch: branch} do
    order =
      order_fixture(branch.id,
        price: 25_000,
        quantity: 2,
        attrs: %{"customer_phone" => "+79991112233", "customer_name" => "Анна"}
      )

    {:ok, lv, html} = live(conn, ~p"/staff/clients/#{order.client_id}")

    assert html =~ "Анна"
    assert html =~ "+79991112233"
    assert html =~ "500 ₽"
    assert has_element?(lv, "#client-summary")
    assert has_element?(lv, "#client-finance-stats")
    assert has_element?(lv, "#client-order-#{order.id}")
    refute has_element?(lv, "#client-order-history-pagination")

    html = lv |> element("#client-order-#{order.id} button") |> render_click()
    assert html =~ "Edit Order"
  end

  test "the orders list opens a modal with a link to the client card", %{
    conn: conn,
    branch: branch
  } do
    order = order_fixture(branch.id, attrs: %{"customer_phone" => "+79991112244"})

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/orders")
    lv |> element("#order-customer-#{order.id}") |> render_click()
    assert has_element?(lv, ~s{#order-customer-modal a[href="/staff/clients/#{order.client_id}"]})
  end

  test "unknown client redirects back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/staff/clients"}}} =
             live(conn, ~p"/staff/clients/#{Ecto.UUID.generate()}")
  end

  test "client card returns to the filtered list", %{conn: conn, branch: branch} do
    order = order_fixture(branch.id, attrs: %{"customer_phone" => "+79991112255"})
    {:ok, lv, _html} = live(conn, ~p"/staff/clients/#{order.client_id}?search=Anna&page=2")

    assert has_element?(
             lv,
             "#staff-header .staff-header-back[href='/staff/clients?page=2&search=Anna']"
           )

    assert has_element?(lv, "a[href='/staff/clients/#{order.client_id}/edit?page=2&search=Anna']")
  end

  test "order history pages through all visible orders without losing the client list link", %{
    branch: branch
  } do
    client = insert(:client)
    other_branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["clients.read", "orders.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = Phoenix.ConnTest.build_conn() |> init_test_session(%{"staff_id" => staff.id})

    orders =
      for number <- 1..51 do
        insert_history_order(client, branch, number)
      end

    [latest | rest] = Enum.sort_by(orders, & &1.id, :desc)
    oldest = List.last(rest)
    outside_scope = insert_history_order(client, other_branch, 1)
    deleted = insert_history_order(client, branch, 52, deleted_at: ~U[2026-01-02 12:00:00Z])

    profile = ~p"/staff/clients/#{client.id}?page=7&return_row=true&search=Anna"
    {:ok, lv, _html} = live(conn, profile)

    pagination = "#client-order-history-pagination"
    assert has_element?(lv, "#{pagination} p", "51 orders")
    assert has_element?(lv, "#client-order-#{latest.id}")
    refute has_element?(lv, "#client-order-#{oldest.id}")
    refute has_element?(lv, "#client-order-#{outside_scope.id}")
    refute has_element?(lv, "#client-order-#{deleted.id}")
    refute has_element?(lv, "#client-finance-stats")

    lv |> element(~s{#{pagination} a[rel="next"]}) |> render_click()

    assert_patch(
      lv,
      ~p"/staff/clients/#{client.id}?orders_page=2&page=7&return_row=true&search=Anna"
    )

    refute has_element?(lv, "#client-order-#{latest.id}")
    refute has_element?(lv, "#client-order-#{oldest.id}")
    assert has_element?(lv, "#{pagination} a[rel='next']")

    lv |> element(~s{#{pagination} a[rel="next"]}) |> render_click()

    assert_patch(
      lv,
      ~p"/staff/clients/#{client.id}?orders_page=3&page=7&return_row=true&search=Anna"
    )

    assert has_element?(lv, "#client-order-#{oldest.id}")
    refute has_element?(lv, "#{pagination} a[rel='next']")

    assert has_element?(
             lv,
             "#staff-header .staff-header-back[href='/staff/clients?page=7&search=Anna#clients-#{client.id}']"
           )

    lv |> element("#client-order-#{oldest.id} button") |> render_click()
    assert has_element?(lv, "#client-order-open-#{oldest.id}")
    assert has_element?(lv, "#client-order-detail-#{oldest.id} td[colspan='4']")

    lv |> form("#{pagination}-page-size", %{"page_size" => "100"}) |> render_change()

    assert_patch(
      lv,
      ~p"/staff/clients/#{client.id}?orders_page=1&orders_page_size=100&page=7&return_row=true&search=Anna"
    )

    assert has_element?(lv, "#client-order-#{latest.id}")
    assert has_element?(lv, "#client-order-#{oldest.id}")
    refute has_element?(lv, "#client-order-#{outside_scope.id}")
    refute has_element?(lv, "#{pagination} nav")
  end

  test "client reader without order and finance rights sees no aggregates", %{branch: branch} do
    order = order_fixture(branch.id, attrs: %{"customer_phone" => "+79991112266"})
    staff = insert(:staff, role: insert(:role, permissions: ["clients.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = Phoenix.ConnTest.build_conn() |> init_test_session(%{"staff_id" => staff.id})

    {:ok, lv, _html} = live(conn, ~p"/staff/clients/#{order.client_id}")
    refute has_element?(lv, "#client-summary")
    refute has_element?(lv, "#client-finance-stats")
    refute has_element?(lv, "#client-order-history-pagination")
    client = Repo.get!(Delivest.Identity.Client, order.client_id)
    assert has_element?(lv, "#staff-header-page-title", client.name || client.phone)
    assert has_element?(lv, "#staff-header .staff-header-back[aria-label='Clients']")
  end

  test "open card refreshes branch history and financial visibility after access changes" do
    first_branch = insert(:branch)
    second_branch = insert(:branch)

    role =
      insert(:role, permissions: ["clients.read", "orders.read", "orders.update", "finance.read"])

    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: first_branch)
    second_assignment = insert(:staff_branch, staff: staff, branch: second_branch)
    {:ok, _staff} = Delivest.Identity.save_last_selected_branch(staff, first_branch)
    client = insert(:client)
    first_order = insert_history_order(client, first_branch, 1, total_amount: 10_000)
    second_order = insert_history_order(client, second_branch, 2, total_amount: 20_000)
    conn = Phoenix.ConnTest.build_conn() |> init_test_session(%{"staff_id" => staff.id})

    {:ok, view, _} = live(conn, ~p"/staff/clients/#{client.id}")
    assert has_element?(view, "#client-order-#{first_order.id}")
    refute has_element?(view, "#client-order-#{second_order.id}")
    assert has_element?(view, "#client-finance-stats")

    Repo.delete!(second_assignment)
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :staff_updated)
    :sys.get_state(view.pid)
    assert has_element?(view, "#client-order-#{first_order.id}")
    refute has_element?(view, "#client-order-#{second_order.id}")

    role |> Ecto.Changeset.change(permissions: ["clients.read", "orders.read"]) |> Repo.update!()
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :role_updated)
    :sys.get_state(view.pid)
    assert has_element?(view, "#client-summary")
    refute has_element?(view, "#client-finance-stats")
    assert has_element?(view, "#client-order-#{first_order.id}")
    refute has_element?(view, "#client-order-#{second_order.id}")

    role |> Ecto.Changeset.change(permissions: ["clients.read"]) |> Repo.update!()
    Cachex.del(:staff_cache, staff.id)
    send(view.pid, :role_updated)
    :sys.get_state(view.pid)
    refute has_element?(view, "#client-summary")
    refute has_element?(view, "#client-order-#{first_order.id}")
  end

  defp insert_history_order(client, branch, number, attrs \\ []) do
    {:ok, cart} =
      Carts.create_cart(%{
        branch_id: branch.id,
        session_id: "client-history-#{branch.id}-#{number}"
      })

    %Order{
      client_id: client.id,
      branch_id: branch.id,
      cart_id: cart.id,
      number: "HISTORY-#{branch.id}-#{number}",
      daily_number: number,
      business_date: ~D[2026-01-01],
      inserted_at: ~U[2026-01-01 12:00:00Z]
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end
end
