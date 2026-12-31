defmodule DelivestWeb.Staff.IntegrationLive.SharedScopeTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  alias Delivest.Repo

  alias DelivestWeb.Staff.IntegrationLive.Presentation

  test "shared context has no branch and network scope" do
    context = Presentation.context(nil)

    assert context.branch == nil
    assert Presentation.state(:zvonok, context).scope == {:network, nil}
    assert Presentation.state(:dadata, context).scope == {:network, nil}
    assert Presentation.state(:yookassa, context).usage == []
    assert Presentation.state(:yandex_eda, context).usage == []
  end

  test "admin opens shared settings without an active branch", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["admin", "integrations.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    for path <- [
          ~p"/staff/integrations/zvonok",
          ~p"/staff/integrations/dadata",
          ~p"/staff/integrations/yookassa",
          ~p"/staff/integrations/yandex-eda"
        ] do
      assert {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#staff-header h1")
      refute has_element?(lv, "#staff-page-header a[aria-label='Back']")
      assert render(lv) =~ "All branches"
    end
  end

  test "shared routes stay network scoped when session and staff prefer another branch", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin", "integrations.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    staff |> Ecto.Changeset.change(last_selected_branch_id: branch.id) |> Repo.update!()

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, index, _} = live(conn, ~p"/staff/integrations")
    assert has_element?(index, "#network-integrations")
    refute has_element?(index, "#branch-integrations")

    for path <- [~p"/staff/integrations/zvonok", ~p"/staff/integrations/dadata"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#staff-header h1")
      assert render(view) =~ "All branches"
    end

    assert Repo.reload!(staff).last_selected_branch_id == branch.id
  end

  test "shared setup keeps actions without adding a separate Back link", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    for {provider, title} <- [
          {"dadata", "Delivery address on the map"},
          {"yookassa", "Online payment"}
        ],
        slug <- [branch.slug, "unknown-branch"] do
      {:ok, view, _} = live(conn, "/staff/integrations/#{provider}?return_branch=#{slug}")

      assert has_element?(view, "#staff-header h1", title)
      assert has_element?(view, "#staff-page-header button[form='#{provider}-settings']")
      refute has_element?(view, "#staff-page-header a[aria-label='Back']")
    end
  end

  test "reader cannot open shared settings without an active branch", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    assert {:error, _redirect} = live(conn, ~p"/staff/integrations/yandex-eda")
  end
end
