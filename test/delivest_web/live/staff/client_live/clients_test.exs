defmodule DelivestWeb.Staff.ClientLive.ClientsTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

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
end
