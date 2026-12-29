defmodule DelivestWeb.Staff.ClientLive.ClientsTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Identity

  describe "clients management page" do
    test "renders the clients page and list view for an admin staff member", %{conn: conn} do
      admin_role = insert(:role, permissions: ["admin"])
      staff = insert(:staff, role: admin_role)
      client = insert(:client, name: "Alice Client")

      conn = init_test_session(conn, %{"staff_id" => staff.id})

      {:ok, _lv, html} = live(conn, ~p"/staff/clients")

      assert html =~ "Clients"
      assert html =~ "Create Client"
      assert html =~ client.name
    end

    test "edit deep link keeps the list search and saves through the sheet", %{conn: conn} do
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      client = insert(:client, name: "Alice Client")
      conn = init_test_session(conn, %{"staff_id" => staff.id})

      {:ok, view, _} = live(conn, ~p"/staff/clients/#{client.id}/edit?search=Alice")
      assert has_element?(view, "#client-slideover-sheet #client-form")
      assert has_element?(view, "#client-form select[name='client[status]']")

      view
      |> form("#client-form", client: %{name: "Alice Updated"})
      |> render_submit()

      assert_patch(view)
      assert has_element?(view, "#clients a", "Alice Updated")
      refute has_element?(view, "#client-form")
      assert has_element?(view, "#clients-search[value='Alice']")
    end
  end

  test "operators at two branches find and edit the same shared clients", %{conn: conn} do
    branches = [insert(:branch), insert(:branch)]
    role = insert(:role, permissions: ["clients.read", "clients.update"])

    staff =
      Enum.map(branches, fn branch ->
        operator = insert(:staff, role: role)
        insert(:staff_branch, staff: operator, branch: branch)
        operator
      end)

    clients = Enum.map(~w(First Second New), &insert(:client, name: "Shared #{&1}"))
    [first_client, second_client, _without_orders] = clients

    first_order =
      order_fixture(hd(branches).id,
        attrs: %{"customer_phone" => first_client.phone, "customer_name" => first_client.name}
      )

    second_order =
      order_fixture(List.last(branches).id,
        attrs: %{"customer_phone" => second_client.phone, "customer_name" => second_client.name}
      )

    assert first_order.client_id == first_client.id
    assert second_order.client_id == second_client.id
    expected_ids = MapSet.new(clients, & &1.id)

    for {operator, branch} <- Enum.zip(staff, branches) do
      staff_conn =
        conn
        |> recycle()
        |> init_test_session(%{"staff_id" => operator.id, "active_branch_id" => branch.id})

      {:ok, view, _} = live(staff_conn, ~p"/staff/clients?search=Shared&page_size=20")

      for client <- clients do
        assert has_element?(view, ~s{#clients a[href^="/staff/clients/#{client.id}"]})
        assert {:ok, fetched} = Identity.get_client(operator, client.id)
        assert fetched.id == client.id
      end

      assert {:ok, {found, meta}} =
               Identity.list_clients(operator, %{
                 "page_size" => 20,
                 "filters" => [%{"field" => "search_term", "op" => "ilike", "value" => "Shared"}]
               })

      assert MapSet.new(found, & &1.id) == expected_ids
      assert meta.total_count == 3
      assert MapSet.new(Identity.search_clients(operator, "Shared"), & &1.id) == expected_ids
    end

    first_conn = init_test_session(recycle(conn), %{"staff_id" => hd(staff).id})
    {:ok, edit_view, _} = live(first_conn, ~p"/staff/clients/#{first_client.id}/edit")
    edit_view |> form("#client-form", client: %{name: "Shared Updated"}) |> render_submit()

    second_conn = init_test_session(recycle(conn), %{"staff_id" => List.last(staff).id})
    {:ok, card, _} = live(second_conn, ~p"/staff/clients/#{first_client.id}")
    assert has_element?(card, "#staff-page-header", "Shared Updated")
    assert {:ok, updated} = Identity.get_client(List.last(staff), first_client.id)
    assert updated.name == "Shared Updated"
  end
end
