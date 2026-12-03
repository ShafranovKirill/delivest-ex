defmodule DelivestWeb.Staff.IntegrationLive.DadataTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Integrations.Dadata

  setup %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)

    %{
      conn: init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id}),
      branch: branch
    }
  end

  test "saves the key and turns the map on", %{conn: conn, branch: branch} do
    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/integrations")
    assert has_element?(lv, "a#integration-dadata")

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/integrations/dadata")

    lv
    |> form("#dadata-settings", dadata: %{api_key: " key ", enabled: "true"})
    |> render_submit()

    assert %{api_key: "key", enabled: true} = Dadata.get_settings()
    assert Dadata.active?()
    assert has_element?(lv, "#dadata-health-summary-credentials", "Filled in")
    assert has_element?(lv, "#dadata-health-summary-usage", "On")

    assert %{"data" => %{"address_map" => true}} =
             conn |> get(~p"/client/franchise") |> json_response(200)
  end

  test "keeps a saved key out of the settings page and preserves it on blank submit", %{
    conn: conn,
    branch: branch
  } do
    secret = "saved-dadata-key-for-test"
    Delivest.Repo.insert!(%Dadata.Settings{api_key: secret, enabled: true})

    {:ok, lv, html} = live(conn, ~p"/staff/b/#{branch}/integrations/dadata")
    refute html =~ secret
    assert has_element?(lv, "#dadata_enabled[role=switch]")
    assert has_element?(lv, "#dadata-branches", branch.name)

    lv
    |> form("#dadata-settings", dadata: %{api_key: "", enabled: "false"})
    |> render_submit()

    assert %{api_key: ^secret, enabled: false} = Dadata.get_settings()
  end

  test "is closed without the admin permission", %{conn: conn, branch: branch} do
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    assert {:error, _redirect} = live(conn, ~p"/staff/b/#{branch}/integrations/dadata")
  end
end
