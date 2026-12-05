defmodule DelivestWeb.Staff.BranchLive.BranchesTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Repo

  test "admin can reach identity and delivery settings", %{conn: conn} do
    branch = insert(:branch, name: "Main Branch")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, lv, _} = live(conn, ~p"/staff/branches")
    assert has_element?(lv, "main #branches-toolbar h1", "Settings for branches")
    assert has_element?(lv, "#branches-toolbar #create-branch")
    assert has_element?(lv, "#branch-edit-#{branch.id}")
    refute has_element?(lv, "#branch-delivery-#{branch.id}")
    refute has_element?(lv, "#branch-delete-#{branch.id}")
  end

  test "delivery-only staff sees accessible branches and delivery without identity controls", %{
    conn: conn
  } do
    own = insert(:branch, is_active: false)
    foreign = insert(:branch)

    staff =
      insert(:staff,
        role:
          insert(:role,
            permissions: [
              "delivery.read",
              "branches.delete",
              "branches.create",
              "branches.update"
            ]
          )
      )

    insert(:staff_branch, staff: staff, branch: own)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, lv, _} = live(conn, ~p"/staff/branches")
    assert has_element?(lv, "#branch-card-#{own.id}", own.name)
    refute has_element?(lv, "#branch-card-#{foreign.id}")
    assert has_element?(lv, "#branch-edit-#{own.id}[href='/staff/branches/#{own.slug}/edit']")
    refute has_element?(lv, "#branch-delivery-#{own.id}")
    refute has_element?(lv, "#branch-delete-#{own.id}")
    refute has_element?(lv, "#branches-toolbar #create-branch")
    refute has_element?(lv, "#branch-card-#{own.id}", "Branch is not active")

    {:ok, overview, _} = live(conn, ~p"/staff/branches/#{own.slug}/edit")
    assert has_element?(overview, "#branch-delivery-card")
    refute has_element?(overview, "#branch-section-general")
    refute has_element?(overview, "#branch-delete-section")
    refute has_element?(overview, "[href='/staff/branches/#{own.slug}/edit/general']")

    assert {:error, {:live_redirect, %{to: "/staff/branches"}}} =
             live(conn, ~p"/staff/branches/#{own.slug}/edit/general")

    overview |> render_hook("reset_board_token", %{})
    overview |> render_hook("confirm_delete", %{"confirmation" => %{"name" => own.name}})
    assert Repo.reload!(own).deleted_at == nil
  end

  test "finance-only and integration-only staff can follow their settings from the branch list",
       %{conn: conn} do
    for {permission, card, suffix} <- [
          {"finance.read", "#branch-payment-card", "finance/payments"},
          {"integrations.read", "#branch-integrations-card", "integrations"}
        ] do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: [permission]))
      insert(:staff_branch, staff: staff, branch: branch)
      session = init_test_session(conn, %{"staff_id" => staff.id})
      {:ok, list, _} = live(session, ~p"/staff/branches")
      assert has_element?(list, "#branch-edit-#{branch.id}")
      {:ok, overview, _} = live(session, ~p"/staff/branches/#{branch.slug}/edit")
      assert has_element?(overview, "#{card}[href='/staff/b/#{branch.slug}/#{suffix}']")
      refute has_element?(overview, "#branch-section-status")

      assert {:error, {:live_redirect, _}} =
               live(session, ~p"/staff/branches/#{branch.slug}/edit/status")
    end
  end

  test "promotions-only staff can reach promotions when branch loyalty is unavailable", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["promotions.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    scope = {:branch, branch.id}
    {:ok, _} = Delivest.Features.configure("promotions", :franchise, true, actor: "test")
    {:ok, _} = Delivest.Features.configure("promotions", scope, true, actor: "test")
    {:ok, _} = Delivest.Features.configure("loyalty", scope, false, actor: "test")
    session = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, overview, _} = live(session, ~p"/staff/branches/#{branch.slug}/edit")

    assert has_element?(
             overview,
             "#branch-promotions-card[href='/staff/b/#{branch.slug}/promotions']"
           )

    refute has_element?(overview, "#branch-bonuses-card")
    refute has_element?(overview, "#branch-loyalty-access")
    {:ok, _, _} = live(session, ~p"/staff/b/#{branch.slug}/promotions")

    {:ok, _} = Delivest.Features.configure("promotions", scope, false, actor: "test")
    {:ok, overview, _} = live(session, ~p"/staff/branches/#{branch.slug}/edit")
    refute has_element?(overview, "#branch-promotions-card")
    assert has_element?(overview, "main", "No branch settings available")
  end

  test "branch list has no delete action even for branch deletion staff", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read", "branches.delete"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, lv, _} = live(conn, ~p"/staff/branches")
    refute has_element?(lv, "#branch-delete-#{branch.id}")
    refute has_element?(lv, "#delete-branch-modal")
    assert Repo.reload!(branch).deleted_at == nil
  end

  test "branch list shows no delete action for inaccessible branches", %{conn: conn} do
    own = insert(:branch)
    foreign = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read", "branches.delete"]))
    insert(:staff_branch, staff: staff, branch: own)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, lv, _} = live(conn, ~p"/staff/branches")

    assert has_element?(lv, "#branch-card-#{own.id}")
    refute has_element?(lv, "#branch-card-#{foreign.id}")
    refute has_element?(lv, "#branch-delete-#{own.id}")
    assert Repo.reload!(own).deleted_at == nil
    assert Repo.reload!(foreign).deleted_at == nil
  end
end
