defmodule DelivestWeb.Staff.IntegrationLive.FrontpadTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Integrations.Crm
  alias Delivest.Integrations.Health
  alias Delivest.Integrations.Frontpad

  @doc false
  def count_select(_event, _measurements, %{query: query}, owner) do
    if self() == owner and Regex.match?(~r/^\s*SELECT\b/i, query),
      do: Process.put(:owner_selects, Process.get(:owner_selects, 0) + 1)
  end

  test "price mismatches read owners of several products in one SELECT" do
    a = insert(:branch)
    b = insert(:branch)
    first = insert_branch_product(a.id)
    second = insert_branch_product(b.id)
    {:ok, _} = Delivest.Relations.attach(Delivest.Repo, b.id, :product, first.id)
    handler = {__MODULE__, make_ref()}
    Process.put(:owner_selects, 0)

    :ok =
      :telemetry.attach(handler, [:delivest, :repo, :query], &__MODULE__.count_select/4, self())

    try do
      assert DelivestWeb.Staff.IntegrationLive.Frontpad.shared_product_ids([first.id, second.id]) ==
               MapSet.new([first.id])

      assert Process.get(:owner_selects) == 1
    after
      :telemetry.detach(handler)
      Process.delete(:owner_selects)
    end
  end

  defp sign_in(conn, branch, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: staff, branch: branch)
    init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
  end

  test "read-only staff cannot trigger refresh or stop sync events", %{conn: conn} do
    branch = insert(:branch)
    Req.Test.stub(Delivest.HTTP.Client, fn _conn -> flunk("Frontpad must not be called") end)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read"]),
        ~p"/staff/b/#{branch}/integrations/frontpad"
      )

    render_hook(lv, "refresh", %{})
    render_hook(lv, "sync_stops", %{})
    assert has_element?(lv, "#frontpad-guide")
    assert has_element?(lv, "#frontpad-settings fieldset[disabled]")
    refute has_element?(lv, "#frontpad-settings fieldset[disabled] button[role=tab]")
    assert has_element?(lv, "#frontpad-sections [role=tablist]")

    assert has_element?(
             lv,
             "#frontpad-sections-tab-connection[aria-controls=frontpad-sections-panel-connection]"
           )

    assert has_element?(
             lv,
             "#frontpad-sections-panel-payments input[name='crm[frontpad][payments][cash]']"
           )

    assert has_element?(lv, "#frontpad-health-summary-capabilities table")

    assert has_element?(lv, ~s(button[phx-value-tab="settings"][aria-pressed="true"]))
    assert has_element?(lv, ~s(button[phx-value-tab="check"][aria-pressed="false"]))
    lv |> element(~s(button[phx-value-tab="check"])) |> render_click()
    assert has_element?(lv, ~s(button[phx-value-tab="settings"][aria-pressed="false"]))
    assert has_element?(lv, ~s(button[phx-value-tab="check"][aria-pressed="true"]))
  end

  test "payment codes and order marks are saved", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "integrations.update"]),
        ~p"/staff/b/#{branch}/integrations/frontpad"
      )

    assert has_element?(lv, "#frontpad-guide[open]")

    lv
    |> form("#frontpad-settings",
      crm: %{
        frontpad: %{
          api_key: "secret",
          payments: %{cash: "1", card_offline: "2", online: "317"},
          tags: %{app: "1500", yandex_eda: "1363", paid_online: "1291"}
        }
      }
    )
    |> render_submit()

    frontpad = Crm.get_branch_settings(branch.id).frontpad
    assert %{cash: "1", card_offline: "2", online: "317"} = frontpad.payments
    assert %{app: "1500", yandex_eda: "1363", paid_online: "1291", staff: nil} = frontpad.tags
  end

  test "status reconciliation is off by default and can be saved", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "integrations.update"]),
        ~p"/staff/b/#{branch}/integrations/frontpad"
      )

    assert has_element?(
             lv,
             "#frontpad-settings input[name='crm[frontpad][status_reconciliation]']"
           )

    refute has_element?(
             lv,
             "#frontpad-settings input[name='crm[frontpad][status_reconciliation]'][checked]"
           )

    lv
    |> form("#frontpad-settings",
      crm: %{frontpad: %{api_key: "secret", status_reconciliation: "true"}}
    )
    |> render_submit()

    assert Crm.get_branch_settings(branch.id).frontpad.status_reconciliation
  end

  test "letters in codes are rejected", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "integrations.update"]),
        ~p"/staff/b/#{branch}/integrations/frontpad"
      )

    html =
      lv
      |> form("#frontpad-settings", crm: %{frontpad: %{payments: %{online: "card"}}})
      |> render_change()

    assert html =~ "has invalid format" or html =~ "неверный формат"
  end

  test "a successful save updates the status without a reload", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "integrations.update"]),
        ~p"/staff/b/#{branch}/integrations/frontpad"
      )

    assert has_element?(lv, "#frontpad-health-summary-credentials", "Not filled in")

    lv
    |> form("#frontpad-settings",
      crm: %{frontpad: %{api_key: "secret"}}
    )
    |> render_submit()

    lv |> element("#frontpad-toggle-sending") |> render_click()

    assert has_element?(lv, "#frontpad-health-summary-credentials", "Filled in")
    assert has_element?(lv, "#frontpad-health-summary-usage", "On")
  end

  test "another open tab updates its saved configuration and sending state", %{conn: conn} do
    branch = insert(:branch)
    conn = sign_in(conn, branch, ["integrations.read", "integrations.update"])
    path = ~p"/staff/b/#{branch}/integrations/frontpad"
    {:ok, first, _} = live(conn, path)
    {:ok, second, _} = live(conn, path)

    assert has_element?(second, "#frontpad-health-summary-credentials", "Not filled in")

    first
    |> form("#frontpad-settings", crm: %{frontpad: %{api_key: "secret"}})
    |> render_submit()

    assert has_element?(second, "#frontpad-health-summary-credentials", "Filled in")
    assert has_element?(second, "#frontpad-health-summary-usage", "Off")

    first |> element("#frontpad-toggle-sending") |> render_click()
    assert has_element?(second, "#frontpad-health-summary-usage", "On")

    first |> element("#frontpad-toggle-sending") |> render_click()
    assert has_element?(second, "#frontpad-health-summary-usage", "Off")
  end

  test "an invalid save keeps the saved status and its connection check", %{conn: conn} do
    branch = insert(:branch)

    Delivest.Repo.insert!(%Delivest.Identity.Branch.BranchInfo{
      branch_id: branch.id,
      crm: %Delivest.Integrations.Crm.BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Delivest.Integrations.Frontpad.Settings{api_key: "key"}
      }
    })

    assert {:ok, _status} = Health.report(:frontpad, branch.id, Frontpad, :ok)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "integrations.update"]),
        ~p"/staff/b/#{branch}/integrations/frontpad"
      )

    lv |> element("button[phx-value-tab=settings]") |> render_click()
    assert render(lv) =~ "Connection checked"

    lv
    |> form("#frontpad-settings",
      crm: %{frontpad: %{api_key: "other", payments: %{online: "card"}}}
    )
    |> render_submit()

    assert render(lv) =~ "Connection checked"
    assert Crm.get_branch_settings(branch.id).frontpad.api_key == "key"
  end

  test "the connection error persists in provider details while the card stays connected", %{
    conn: conn
  } do
    branch = insert(:branch)

    Delivest.Repo.insert!(%Delivest.Identity.Branch.BranchInfo{
      branch_id: branch.id,
      crm: %Delivest.Integrations.Crm.BranchSettings{
        enabled: true,
        provider: :frontpad,
        frontpad: %Delivest.Integrations.Frontpad.Settings{api_key: "key"}
      }
    })

    conn = sign_in(conn, branch, ["integrations.read", "integrations.update"])
    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/integrations/frontpad")
    lv |> element("button[phx-value-tab=settings]") |> render_click()
    assert render(lv) =~ "Connection not checked"

    Req.Test.stub(
      Delivest.HTTP.Client,
      &Req.Test.json(&1, %{"result" => "error", "error" => "invalid_secret"})
    )

    assert lv |> element("#frontpad-health-check") |> render_click() =~ "Access error"

    {:ok, overview, _html} = live(conn, ~p"/staff/b/#{branch}/integrations")
    assert has_element?(overview, "#integration-frontpad-state", ~r/^Connected$/)

    {:ok, reopened, _html} = live(conn, ~p"/staff/b/#{branch}/integrations/frontpad")
    reopened |> element("button[phx-value-tab=settings]") |> render_click()
    assert render(reopened) =~ "Access error"

    Req.Test.stub(
      Delivest.HTTP.Client,
      &Req.Test.json(&1, %{"result" => "success", "error" => "no_stops"})
    )

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/integrations/frontpad")
    lv |> element("button[phx-value-tab=settings]") |> render_click()
    assert lv |> element("#frontpad-health-check") |> render_click() =~ "Connection checked"
  end
end
