defmodule DelivestWeb.Staff.ClientLive.ClientsTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Identity
  alias Delivest.Repo

  describe "clients management page" do
    test "canonicalizes legacy size and clamps an out-of-range page", %{conn: conn} do
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      for number <- 1..20, do: insert(:client, name: "Page client #{number}")
      conn = init_test_session(conn, %{"staff_id" => staff.id})

      {:ok, short_view, _} = live(conn, "/staff/clients")
      refute has_element?(short_view, "[data-slot='pagination']")
      assert {:ok, {short_rows, _}} = Identity.list_clients(staff, %{"page_size" => 20})
      assert length(short_rows) == 20

      insert(:client, name: "Page client 21")

      assert {:error, {:live_redirect, %{to: "/staff/clients?page=1&page_size=20"}}} =
               live(conn, "/staff/clients?page=1&page_size=25")

      {:ok, view, _} = live(conn, "/staff/clients?page=1&page_size=20")
      assert has_element?(view, "[data-slot='pagination']")
      assert has_element?(view, "#page-size-form-size option[value='20'][selected]")

      assert {:ok, {second_rows, second_meta}} =
               Identity.list_clients(staff, %{"page" => 2, "page_size" => 20})

      assert length(second_rows) == 1
      assert second_meta.total_count == 21

      assert {:error, {:live_redirect, %{to: "/staff/clients?page=1&page_size=20"}}} =
               live(conn, "/staff/clients?page=1&page_size=10")

      assert {:error, {:live_redirect, %{to: "/staff/clients?page=2&page_size=20"}}} =
               live(conn, "/staff/clients?page=999&page_size=20")
    end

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

  test "an open clients list exits when read permission is revoked", %{conn: conn} do
    role = insert(:role, permissions: ["clients.read"])
    staff = insert(:staff, role: role)
    insert(:client, name: "Private client")
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, view, _} = live(conn, ~p"/staff/clients")
    assert has_element?(view, "#clients", "Private client")

    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()
    render_patch(view, ~p"/staff/clients?search=Private")

    assert_redirect(view, ~p"/staff")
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
    assert has_element?(card, "#staff-header-page-title", "Shared Updated")
    assert {:ok, updated} = Identity.get_client(List.last(staff), first_client.id)
    assert updated.name == "Shared Updated"
  end

  test "switching the working branch keeps the shared search and client card", %{conn: conn} do
    first = insert(:branch)
    second = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["clients.read", "orders.read"]))
    insert(:staff_branch, staff: staff, branch: first)
    insert(:staff_branch, staff: staff, branch: second)
    client = insert(:client, name: "Shared Alice")
    blocked = insert(:client, name: "Shared Blocked", status: :blocked)

    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, neutral, _} = live(conn, ~p"/staff/clients")
    assert has_element?(neutral, "#header-branch summary")
    refute has_element?(neutral, "#header-branch summary[aria-label='Network']")

    conn = get(conn, "/staff/branches/select/#{first.id}")
    assert redirected_to(conn) == "/staff/b/#{first.slug}/orders"
    conn = recycle(conn)

    status_filter =
      "filters%5B0%5D%5Bfield%5D=status&filters%5B0%5D%5Bop%5D=%3D%3D&filters%5B0%5D%5Bvalue%5D=active"

    list_path = "/staff/clients?search=Shared&page_size=20&#{status_filter}"
    {:ok, list, _} = live(conn, list_path)
    assert has_element?(list, "#header-branch summary[aria-label='#{first.name}']")
    assert has_element?(list, ~s{#clients a[href^="/staff/clients/#{client.id}"]})
    refute has_element?(list, ~s{#clients a[href^="/staff/clients/#{blocked.id}"]})

    second_link =
      "/staff/branches/select/#{second.id}?" <> URI.encode_query(%{"from" => list_path})

    assert has_element?(list, "#header-branch-#{second.id}[href='#{second_link}']")
    refute has_element?(list, "#header-branch-#{second.id} .staff-branch-fallback")

    conn = get(conn, second_link)
    assert URI.parse(redirected_to(conn)).path == "/staff/clients"

    assert URI.decode_query(URI.parse(redirected_to(conn)).query) ==
             URI.decode_query(URI.parse(list_path).query)

    assert Repo.reload!(staff).last_selected_branch_id == second.id
    conn = recycle(conn)

    {:ok, searched, _} = live(conn, list_path)
    assert has_element?(searched, "#header-branch summary[aria-label='#{second.name}']")
    assert has_element?(searched, ~s{#clients a[href^="/staff/clients/#{client.id}"]})
    refute has_element?(searched, ~s{#clients a[href^="/staff/clients/#{blocked.id}"]})

    card_path = "/staff/clients/#{client.id}?search=Shared&page=2&#{status_filter}"
    {:ok, card, _} = live(conn, card_path)
    assert has_element?(card, "#header-branch summary[aria-label='#{second.name}']")

    first_link =
      "/staff/branches/select/#{first.id}?" <> URI.encode_query(%{"from" => card_path})

    assert has_element?(card, "#header-branch-#{first.id}[href='#{first_link}']")
    refute has_element?(card, "#header-branch-#{first.id} .staff-branch-fallback")

    conn = get(conn, first_link)
    assert URI.parse(redirected_to(conn)).path == "/staff/clients/#{client.id}"

    assert URI.decode_query(URI.parse(redirected_to(conn)).query) ==
             URI.decode_query(URI.parse(card_path).query)

    assert Repo.reload!(staff).last_selected_branch_id == first.id
    {:ok, same_card, _} = live(recycle(conn), card_path)
    assert has_element?(same_card, "#staff-header-page-title", client.name)
    assert has_element?(same_card, "#header-branch summary[aria-label='#{first.name}']")
  end
end
