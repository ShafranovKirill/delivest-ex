defmodule DelivestWeb.Staff.IntegrationLive.SharedScopeTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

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
      assert render(element(lv, "#staff-page-header")) =~ ~s(href="/staff/integrations")
      assert render(lv) =~ "All branches"
    end
  end

  test "setup opened from a branch returns to the original branch editor", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    for {provider, editor} <- [{"dadata", "delivery/address"}, {"yookassa", "finance/payments"}] do
      {:ok, view, _} = live(conn, "/staff/integrations/#{provider}?return_branch=#{branch.slug}")
      assert has_element?(view, "#staff-page-header a[href='/staff/b/#{branch.slug}/#{editor}']")
      {:ok, view, _} = live(conn, "/staff/integrations/#{provider}?return_branch=unknown-branch")
      assert has_element?(view, "#staff-page-header a[href='/staff/integrations']")
    end
  end

  test "reader cannot open shared settings without an active branch", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    assert {:error, _redirect} = live(conn, ~p"/staff/integrations/yandex-eda")
  end
end
