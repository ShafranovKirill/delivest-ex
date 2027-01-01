defmodule DelivestWeb.Staff.BranchLive.EditTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Identity.Branch
  alias Delivest.Intake
  alias Delivest.Repo

  setup %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    %{conn: init_test_session(conn, %{"staff_id" => staff.id})}
  end

  test "branch settings are split into sections", %{conn: conn} do
    insert(:branch, slug: "split")

    {:ok, lv, html} = live(conn, ~p"/staff/branches/split/edit")
    refute html =~ "branch-form"

    assert has_element?(
             lv,
             "#branch-content-navigation a[href='/staff/branches/split/edit/general']"
           )

    assert has_element?(lv, "#branch-topic-0")
    assert has_element?(lv, "#branch-delivery-card[href='/staff/b/split/delivery']")

    for section <-
          ~w(general status rating cancellation fulfillment location hours preorders kitchen board links) do
      assert has_element?(
               lv,
               ~s(#branch-section-#{section}[href="/staff/branches/split/edit/#{section}"])
             )
    end

    refute has_element?(lv, "#branch-section-ycart")

    assert {:error, {:live_redirect, %{to: "/staff/branches/split/edit"}}} =
             live(conn, ~p"/staff/branches/split/edit/unknown")
  end

  test "status settings render compact switches without extra checkbox labels", %{conn: conn} do
    branch = insert(:branch, slug: "compact-status")
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/status")

    assert has_element?(view, "#branch-active-row input[role='switch']")

    assert has_element?(
             view,
             "#branch-maintenance-settings input[role='switch'][aria-describedby~='branch-maintenance-settings-description']"
           )

    refute has_element?(view, "#branch-active-row .staff-label-text")
  end

  test "legacy YCart URL redirects only staff with integration read access", %{conn: conn} do
    branch = insert(:branch, slug: "legacy-ycart")

    assert {:error, {:live_redirect, %{to: "/staff/b/legacy-ycart/integrations/ycart"}}} =
             live(conn, ~p"/staff/branches/#{branch.slug}/edit/ycart")

    branch_editor =
      insert(:staff,
        role: insert(:role, permissions: ["branches.read", "branches.update"])
      )

    insert(:staff_branch, staff: branch_editor, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => branch_editor.id})

    assert {:error, {:live_redirect, %{to: "/staff/branches"}}} =
             live(conn, ~p"/staff/branches/#{branch.slug}/edit/ycart")
  end

  test "branch form ignores submitted YCart fields" do
    alias DelivestWeb.Staff.BranchLive.BranchForm

    changeset =
      BranchForm.new()
      |> BranchForm.changeset(%{
        "name" => "Without YCart",
        "slug" => "without-ycart",
        "ycart_settings" => %{"enabled" => true, "yandex_org_id" => "123"}
      })

    {_branch_params, info_params} = BranchForm.to_params(changeset)
    refute Map.has_key?(info_params, "ycart_settings")
  end

  test "a section saves and goes back to the sections", %{conn: conn} do
    branch = insert(:branch, name: "Old name", slug: "old-name")

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/old-name/edit/general")
    refute has_element?(lv, "#branch-form input[name='branch_form[vk_url]']")

    assert has_element?(lv, "#branch-form [data-staff-settings-panel][hidden] #branch-save")
    refute has_element?(lv, "#staff-page-header-actions button[form='branch-form']")

    assert {:error, {:live_redirect, %{to: "/staff/branches/new-name/edit"}}} =
             lv
             |> form("#branch-form", branch_form: %{name: "New name", slug: "new-name"})
             |> render_submit()

    assert Repo.reload!(branch).name == "New name"
  end

  test "editing a URL branch keeps the other branch and saved preference intact", %{conn: conn} do
    selected = insert(:branch, name: "Selected branch", slug: "selected-settings")
    preferred = insert(:branch, name: "Preferred branch", slug: "preferred-settings")
    staff_id = get_session(conn, "staff_id")
    staff = Repo.get!(Delivest.Identity.Staff, staff_id)
    staff |> Ecto.Changeset.change(last_selected_branch_id: preferred.id) |> Repo.update!()
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => preferred.id})

    {:ok, view, _} = live(conn, ~p"/staff/branches/#{selected.slug}/edit/general")
    assert has_element?(view, "#branch_form_name[value='Selected branch']")

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form", branch_form: %{name: "Updated selected branch"})
             |> render_submit()

    assert Repo.reload!(selected).name == "Updated selected branch"
    assert Repo.reload!(preferred).name == "Preferred branch"
    assert Repo.reload!(staff).last_selected_branch_id == preferred.id
  end

  test "background intake updates only refresh the open branch", %{conn: conn} do
    open_branch = insert(:branch, slug: "intake-open")
    other_branch = insert(:branch, slug: "intake-other")
    Repo.insert!(%Branch.BranchInfo{branch_id: open_branch.id})
    Repo.insert!(%Branch.BranchInfo{branch_id: other_branch.id})

    staff =
      Delivest.Identity.Staff
      |> Repo.get!(get_session(conn, "staff_id"))
      |> Repo.preload([:role, :branches])

    {:ok, view, _} = live(conn, ~p"/staff/branches/#{open_branch.slug}/edit")
    assert has_element?(view, "#intake-dialog")
    refute has_element?(view, "#intake-status")

    assert {:ok, %{mode: :paused}} = Intake.pause(staff, other_branch, 15)
    send(view.pid, {:intake_changed, other_branch.id})
    refute has_element?(view, "#intake-status")

    assert {:ok, %{mode: :paused}} = Intake.pause(staff, open_branch, 15)
    assert has_element?(view, "#intake-status", "Orders are paused until")
  end

  test "a rejected draft remains in the branch editor until discarded", %{conn: conn} do
    branch = insert(:branch, name: "Original", slug: "discard-draft")
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")

    view
    |> form("#branch-form",
      branch_form: %{name: "New draft", phone_number: "wrong"}
    )
    |> render_submit()

    assert_push_event(view, "staff:form-failed", %{id: "branch-form"})
    assert has_element?(view, "#branch_form_phone_number[aria-invalid=true][value=wrong]")
    assert has_element?(view, "#branch_form_name[value='New draft']")
    assert Repo.reload!(branch).name == "Original"

    view |> element("#branch-form-discard") |> render_click()
    assert_push_event(view, "staff:settings-reset", %{id: "branch-form"})
    assert has_element?(view, "#branch_form_name[value=Original]")
    refute has_element?(view, "#branch_form_phone_number[aria-invalid]")
  end

  test "discard rejects delayed validation and submission from the previous draft", %{conn: conn} do
    branch = insert(:branch, name: "Original", slug: "discard-delayed-draft")
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    old_generation = draft_generation(view)

    view |> element("#branch-form-discard") |> render_click()
    assert draft_generation(view) != old_generation

    delayed_form_event(view, "validate", old_generation, draft_context(view), "Late draft")

    assert has_element?(view, "#branch_form_name[value=Original]")

    delayed_form_event(view, "save", old_generation, draft_context(view), "Late save")

    assert Repo.reload!(branch).name == "Original"
  end

  test "first validation restores a reconnect draft and later stale recovery is ignored", %{
    conn: conn
  } do
    branch = insert(:branch, name: "Original", slug: "recover-draft")
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")

    delayed_form_event(view, "validate", "previous-connection", draft_context(view), "Draft")

    assert has_element?(view, "#branch_form_name[value=Draft]")
    assert draft_generation(view) == "previous-connection"

    delayed_form_event(view, "validate", "older-draft", draft_context(view), "Late")

    assert has_element?(view, "#branch_form_name[value=Draft]")
  end

  defp draft_generation(view) do
    [_, generation] = Regex.run(~r/name="draft_generation" value="([^"]+)"/, render(view))
    generation
  end

  test "reconnect recovery rejects a draft from another branch", %{conn: conn} do
    first = insert(:branch, slug: "draft-first")
    second = insert(:branch, name: "Second", slug: "draft-second")
    {:ok, first_view, _} = live(conn, ~p"/staff/branches/#{first.slug}/edit/general")
    old_context = draft_context(first_view)
    {:ok, second_view, _} = live(conn, ~p"/staff/branches/#{second.slug}/edit/general")

    delayed_form_event(
      second_view,
      "validate",
      "previous-connection",
      old_context,
      "Wrong branch"
    )

    assert has_element?(second_view, "#branch_form_name[value=Second]")
  end

  test "reconnect recovery rejects a draft from another staff member on the same branch", %{
    conn: conn
  } do
    branch = insert(:branch, name: "Original", slug: "staff-draft")
    {:ok, first_view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    first_context = draft_context(first_view)

    second_staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    second_conn = init_test_session(conn, %{"staff_id" => second_staff.id})
    {:ok, second_view, _} = live(second_conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    refute draft_context(second_view) == first_context

    delayed_form_event(
      second_view,
      "validate",
      "previous-connection",
      first_context,
      "Other draft"
    )

    assert has_element?(second_view, "#branch_form_name[value=Original]")

    delayed_form_event(second_view, "save", "previous-connection", first_context, "Other save")
    assert Repo.reload!(branch).name == "Original"
  end

  defp draft_context(view) do
    [_, context] = Regex.run(~r/name="draft_context" value="([^"]+)"/, render(view))
    context
  end

  defp delayed_form_event(view, event, generation, context, name) do
    [target] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#branch-form")
      |> LazyHTML.attribute("phx-target")

    view
    |> with_target(String.to_integer(target))
    |> render_hook(event, %{
      "draft_generation" => generation,
      "draft_context" => context,
      "branch_form" => %{"name" => name}
    })
  end

  test "preorder settings preserve hours and other fulfillment fields", %{conn: conn} do
    branch = insert(:branch, slug: "preorder-hours")
    hours = %{"monday" => %{"enabled" => true, "open" => "10:00", "close" => "22:00"}}
    Repo.insert!(%Branch.BranchInfo{branch_id: branch.id, working_hours: hours})
    path = ~p"/staff/branches/#{branch.slug}/edit/preorders"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#branch-preorders input[type=number][value='2']")
    assert has_element?(view, "#branch-preorder-enabled-row label[for$='preorder_enabled']")

    assert has_element?(
             view,
             "#branch-preorder-days-row input[aria-describedby~='branch-preorder-days-row-description'][aria-describedby*='preorder_days-unit']"
           )

    for days <- ["-1", "31"] do
      view
      |> form("#branch-form", branch_form: %{fulfillment: %{preorder_days: days}})
      |> render_submit()

      assert Repo.get_by!(Branch.BranchInfo, branch_id: branch.id).fulfillment.preorder_days == 2
    end

    assert {:error, {:live_redirect, _}} =
             render_submit(element(view, "#branch-form"), %{
               "branch_form" => %{
                 "fulfillment" => %{
                   "preorder_days" => "0",
                   "preorder_when_closed" => "false",
                   "delivery" => "false"
                 }
               }
             })

    info = Repo.get_by!(Branch.BranchInfo, branch_id: branch.id)
    assert info.working_hours == hours
    assert info.fulfillment.delivery
    assert info.fulfillment.preorder_days == 0
    refute info.fulfillment.preorder_when_closed
    {:ok, view, _} = live(conn, path)

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form", branch_form: %{fulfillment: %{preorder_enabled: "false"}})
             |> render_submit()

    refute Repo.get_by!(Branch.BranchInfo, branch_id: branch.id).fulfillment.preorder_enabled
  end

  test "kitchen settings use compact rows and retain checkbox false and lead minutes", %{
    conn: conn
  } do
    branch = insert(:branch, slug: "compact-kitchen")
    path = ~p"/staff/branches/#{branch.slug}/edit/kitchen"
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#branch-kitchen-enabled-row input[role='switch']")
    assert has_element?(view, "#branch-kitchen-lead-row label[for$='lead_minutes']")

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form",
               branch_form: %{kitchen: %{enabled: "false", lead_minutes: "23"}}
             )
             |> render_submit()

    kitchen = Repo.get_by!(Branch.BranchInfo, branch_id: branch.id).kitchen
    refute kitchen.enabled
    assert kitchen.lead_minutes == 23
  end

  test "preorder row validation and conflict retain the entered draft", %{conn: conn} do
    branch = insert(:branch, slug: "compact-preorder-draft")
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/preorders")

    view
    |> form("#branch-form", branch_form: %{fulfillment: %{preorder_days: "31"}})
    |> render_change()

    assert has_element?(view, "#branch-preorder-days-row input[value='31'][aria-invalid='true']")

    view
    |> form("#branch-form", branch_form: %{fulfillment: %{preorder_days: "3"}})
    |> render_change()

    branch |> Branch.changeset(%{"name" => "External change"}) |> Repo.update!()
    view |> form("#branch-form") |> render_submit()

    assert has_element?(view, "#branch-form-conflict[role='alert']")
    assert has_element?(view, "#branch-preorder-days-row input[value='3']")

    staff = Repo.get!(Delivest.Identity.Staff, get_session(conn, "staff_id"))
    role = Repo.get!(Delivest.Identity.Role, staff.role_id)
    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()
    view |> element("#branch-form-conflict button[phx-click=reload]") |> render_click()
    assert has_element?(view, "#branch-form-conflict[role='alert']")
    assert has_element?(view, "#branch-preorder-days-row input[value='3']")
  end

  test "working day can be turned off and back on without losing its hours", %{conn: conn} do
    branch = insert(:branch, slug: "weekly-hours")
    path = ~p"/staff/branches/#{branch.slug}/edit/hours"

    {:ok, view, _} = live(conn, path)

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form",
               branch_form: %{
                 working_hours: %{
                   monday: %{enabled: "true", open: "09:00", close: "18:00"}
                 }
               }
             )
             |> render_submit()

    {:ok, view, _} = live(conn, path)

    assert has_element?(
             view,
             "input[name='branch_form[working_hours][monday][enabled]'][type='checkbox'][checked]"
           )

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form",
               branch_form: %{working_hours: %{monday: %{enabled: "false"}}}
             )
             |> render_submit()

    assert %{"enabled" => false, "open" => "09:00", "close" => "18:00"} =
             Repo.preload(branch, :info, force: true).info.working_hours["monday"]

    {:ok, view, _} = live(conn, path)

    refute has_element?(
             view,
             "input[name='branch_form[working_hours][monday][enabled]'][type='checkbox'][checked]"
           )

    assert has_element?(
             view,
             "input[name='branch_form[working_hours][monday][open]'][value='09:00']"
           )

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form", branch_form: %{working_hours: %{monday: %{enabled: "true"}}})
             |> render_submit()

    assert %{"enabled" => true, "open" => "09:00", "close" => "18:00"} =
             Repo.preload(branch, :info, force: true).info.working_hours["monday"]
  end

  test "reload refreshes a stale cache and rebases the next save", %{conn: conn} do
    branch = insert(:branch, name: "Original", slug: "reload-cache")
    info = Repo.insert!(%Branch.BranchInfo{branch_id: branch.id, city: "Old city"})
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    old_generation = draft_generation(view)

    cached = Repo.preload(branch, :info)
    Cachex.put(:branch_cache, branch.id, cached)
    branch |> Ecto.Changeset.change(name: "External name") |> Repo.update!()
    info |> Ecto.Changeset.change(city: "New city") |> Repo.update!()

    view |> form("#branch-form", branch_form: %{name: "Draft"}) |> render_submit()
    assert has_element?(view, "#branch-form-conflict[role='alert']")
    view |> element("#branch-form-conflict button[phx-click=reload]") |> render_click()
    assert draft_generation(view) != old_generation
    assert has_element?(view, "#branch_form_name[value='External name']")
    refute has_element?(view, "#branch-form-conflict")

    delayed_form_event(view, "validate", old_generation, draft_context(view), "Late draft")

    assert has_element?(view, "#branch_form_name[value='External name']")

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#branch-form", branch_form: %{name: "Saved after reload"})
             |> render_submit()

    assert Repo.reload!(branch).name == "Saved after reload"
    assert Repo.reload!(info).city == "New city"
  end

  test "revoked branch update permission blocks an open form", %{conn: conn} do
    branch = insert(:branch, name: "Original", slug: "revoked-form")
    role = insert(:role, permissions: ["branches.read", "branches.update"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, lv, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    role |> Ecto.Changeset.change(permissions: ["branches.read"]) |> Repo.update!()

    lv
    |> form("#branch-form", branch_form: %{name: "Forbidden change"})
    |> render_submit()

    assert Repo.reload!(branch).name == "Original"
    assert has_element?(lv, "#branch_form_name[value='Forbidden change']")
    assert_push_event(lv, "staff:form-failed", %{id: "branch-form"})
  end

  test "reload after a conflict keeps the draft when branch read access is revoked", %{
    conn: conn
  } do
    branch = insert(:branch, name: "Original", slug: "revoked-reload")
    role = insert(:role, permissions: ["branches.read", "branches.update"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    branch |> Branch.changeset(%{"name" => "External change"}) |> Repo.update!()

    view |> form("#branch-form", branch_form: %{name: "My draft"}) |> render_submit()
    assert has_element?(view, "#branch-form-conflict[role='alert']")

    role |> Ecto.Changeset.change(permissions: ["branches.update"]) |> Repo.update!()
    view |> element("#branch-form-conflict button[phx-click=reload]") |> render_click()

    assert has_element?(view, "#branch-form-conflict[role='alert']")
    assert has_element?(view, "#branch_form_name[value='My draft']")
    refute render(view) =~ "External change"
    assert Repo.reload!(branch).name == "External change"
  end

  test "a new branch is created from the page", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/staff/branches/new")
    refute has_element?(lv, "#branch-delete-section")
    assert has_element?(lv, "#branch-form #branch_form_address")
    assert has_element?(lv, "#staff-page-header-actions #branch-save[form=branch-form]")
    assert has_element?(lv, "#branch-form a[href='/staff/branches']", "Cancel")
    refute has_element?(lv, "#branch-form[data-staff-settings], [data-staff-settings-panel]")

    assert {:error, {:live_redirect, %{to: "/staff/branches/fresh/edit"}}} =
             lv
             |> form("#branch-form",
               branch_form: %{name: "Fresh", slug: "fresh", city: "Tyumen", address: "Lena 10"}
             )
             |> render_submit()

    assert %{city: "Tyumen", address: "Lena 10"} =
             Repo.get_by!(Branch, slug: "fresh") |> Repo.preload(:info) |> Map.fetch!(:info)
  end

  test "branch deletion stays collapsed, requires exact name, and resets on cancel", %{
    conn: conn
  } do
    branch = insert(:branch, name: "Delete me", slug: "delete-me")

    Repo.insert!(%Branch.BranchInfo{
      branch_id: branch.id,
      city: "Moscow",
      address: "Long Street 10"
    })

    {:ok, overview, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit")
    refute has_element?(overview, "#branch-delete-section")

    {:ok, lv, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    assert has_element?(lv, "#branch-delete-open[aria-expanded='false']")
    refute has_element?(lv, "#branch-delete-form")

    lv |> element("#branch-delete-open") |> render_click()
    assert has_element?(lv, "#branch-delete-open[aria-expanded='true']")
    assert has_element?(lv, "#branch-delete-confirm[disabled]")
    assert has_element?(lv, "#branch-delete-form p", "Moscow, Long Street 10")

    lv |> form("#branch-delete-form", confirmation: %{name: "wrong"}) |> render_change()
    assert has_element?(lv, "#branch-delete-confirm[disabled]")
    lv |> render_hook("confirm_delete", %{"confirmation" => %{"name" => "wrong"}})
    assert is_nil(Repo.reload!(branch).deleted_at)

    lv |> element("#branch-delete-form button[phx-click='cancel_delete']") |> render_click()
    refute has_element?(lv, "#branch-delete-form")
    lv |> element("#branch-delete-open") |> render_click()
    assert has_element?(lv, "#branch-delete-confirm[disabled]")

    lv |> form("#branch-delete-form", confirmation: %{name: "Delete me"}) |> render_change()
    refute has_element?(lv, "#branch-delete-confirm[disabled]")

    assert {:error, {:live_redirect, %{to: "/staff/branches"}}} =
             lv |> form("#branch-delete-form") |> render_submit()

    assert Repo.reload!(branch).deleted_at
  end

  test "without branches.delete the general page has no deletion section", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read", "branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})

    {:ok, lv, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/general")
    refute has_element?(lv, "#branch-delete-section")
    lv |> render_hook("confirm_delete", %{"confirmation" => %{"name" => branch.name}})
    assert is_nil(Repo.reload!(branch).deleted_at)
  end

  test "a forged cancellation field on the fulfillment form cannot change cancellation policy", %{
    conn: conn
  } do
    branch = insert(:branch)
    {:ok, view, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/fulfillment")
    refute has_element?(view, "[name='branch_form[fulfillment][client_cancellation]']")

    assert {:error, {:live_redirect, _}} =
             view
             |> element("#branch-form")
             |> render_submit(%{
               "branch_form" => %{
                 "fulfillment" => %{"delivery" => "false", "client_cancellation" => "false"}
               }
             })

    settings = Repo.preload(branch, :info, force: true).info.fulfillment
    refute settings.delivery
    assert settings.client_cancellation
  end

  test "manual rating can be saved and cleared", %{conn: conn} do
    branch = insert(:branch, slug: "rated")

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/rated/edit/rating")

    assert {:error, {:live_redirect, _}} =
             lv
             |> form("#branch-form", branch_form: %{manual_rating: "4.5"})
             |> render_submit()

    assert %{manual_rating: 4.5} = Repo.preload(branch, :info, force: true).info

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/rated/edit/rating")
    lv |> element("button[phx-click='clear_rating']") |> render_click()

    assert {:error, {:live_redirect, _}} = lv |> form("#branch-form") |> render_submit()
    assert %{manual_rating: nil} = Repo.preload(branch, :info, force: true).info
  end

  test "taken slug is shown on the form", %{conn: conn} do
    insert(:branch, slug: "taken")
    insert(:branch, slug: "mine")

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/mine/edit/general")

    html = lv |> form("#branch-form", branch_form: %{slug: "taken"}) |> render_submit()
    assert html =~ "has already been taken"
  end

  test "stale branch form keeps the draft and requires an explicit reload", %{conn: conn} do
    branch = insert(:branch, name: "Original", slug: "stale-branch")
    {:ok, lv, _html} = live(conn, ~p"/staff/branches/stale-branch/edit/general")

    branch |> Branch.changeset(%{"name" => "External change"}) |> Repo.update!()

    lv
    |> form("#branch-form", branch_form: %{name: "My draft"})
    |> render_submit()

    assert has_element?(lv, "#branch-form-conflict[role='alert']")
    assert has_element?(lv, "#branch-form input[name='branch_form[name]'][value='My draft']")
    assert Repo.reload!(branch).name == "External change"

    lv |> element("#branch-form-conflict button[phx-click='reload']") |> render_click()
    refute has_element?(lv, "#branch-form-conflict")

    assert has_element?(
             lv,
             "#branch-form input[name='branch_form[name]'][value='External change']"
           )
  end

  test "two open editors retain the losing draft until reload", %{conn: conn} do
    branch = insert(:branch, name: "Original", slug: "two-editors")
    path = ~p"/staff/branches/#{branch.slug}/edit/general"
    {:ok, first, _} = live(conn, path)
    {:ok, second, _} = live(conn, path)

    assert {:error, {:live_redirect, _}} =
             first |> form("#branch-form", branch_form: %{name: "First"}) |> render_submit()

    second |> form("#branch-form", branch_form: %{name: "Second"}) |> render_submit()
    assert has_element?(second, "#branch-form-conflict[role='alert']")
    assert has_element?(second, "#branch_form_name[value=Second]")
    assert Repo.reload!(branch).name == "First"

    second |> element("#branch-form-conflict button[phx-click=reload]") |> render_click()
    assert has_element?(second, "#branch_form_name[value=First]")
  end

  test "the branch point is found by address and moved on the map", %{conn: conn} do
    Repo.insert!(%Delivest.Integrations.Dadata.Settings{api_key: "key", enabled: true})
    branch = insert(:branch, slug: "located")

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, %{
        "suggestions" => [
          %{
            "value" => "г Тюмень, ул Республики, д 10",
            "data" => %{
              "city" => "Тюмень",
              "street_with_type" => "ул Республики",
              "house" => "10",
              "geo_lat" => "57.15",
              "geo_lon" => "65.53"
            }
          }
        ]
      })
    end)

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/located/edit/location")

    lv
    |> element("#branch-form")
    |> render_change(%{"_target" => ["location_query"], "location_query" => "республики 10"})

    lv |> element("#location-suggestions button") |> render_click()
    assert_push_event(lv, "location:center", %{lat: 57.15, lng: 65.53})

    lv
    |> element("#branch-location-map")
    |> render_hook("location_moved", %{lat: 57.2, lng: 65.6})

    assert {:error, {:live_redirect, _}} = lv |> form("#branch-form") |> render_submit()

    assert %{
             address: "г Тюмень, ул Республики, д 10",
             city: "Тюмень",
             latitude: 57.2,
             longitude: 65.6
           } = Repo.preload(branch, :info, force: true).info
  end

  test "location saves normalize legacy missing customer cancellation and preserve explicit false",
       %{
         conn: conn
       } do
    for {slug, cancellation} <- [{"legacy-cancellation", nil}, {"disabled-cancellation", false}] do
      branch = insert(:branch, slug: slug)
      Repo.insert!(%Delivest.Identity.Branch.BranchInfo{branch_id: branch.id})

      if is_nil(cancellation) do
        set_legacy_fulfillment_field(branch, "client_cancellation")
      else
        Ecto.Adapters.SQL.query!(
          Repo,
          "UPDATE branch_info SET fulfillment = jsonb_set(fulfillment, '{client_cancellation}', 'false'::jsonb, true) WHERE branch_id::text = $1",
          [branch.id]
        )
      end

      {:ok, lv, _} = live(conn, ~p"/staff/branches/#{slug}/edit/location")

      assert {:error, {:live_redirect, _}} =
               lv
               |> form("#branch-form", branch_form: %{latitude: "57.2", longitude: "65.6"})
               |> render_submit()

      info = Repo.get_by!(Delivest.Identity.Branch.BranchInfo, branch_id: branch.id)
      assert info.latitude == 57.2
      assert info.longitude == 65.6

      assert info.fulfillment.client_cancellation ==
               if(is_nil(cancellation), do: true, else: false)
    end
  end

  test "nested domain save error is visible and releases the pending save", %{conn: conn} do
    branch = insert(:branch, slug: "legacy-delivery")
    Repo.insert!(%Delivest.Identity.Branch.BranchInfo{branch_id: branch.id})
    set_legacy_fulfillment_field(branch, "delivery")

    {:ok, lv, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/location")

    lv
    |> form("#branch-form", branch_form: %{latitude: "57.2", longitude: "65.6"})
    |> render_submit()

    assert_push_event(lv, "staff:form-failed", %{id: "branch-form"})
    assert has_element?(lv, "#branch-form-errors a[href='#branch_form_fulfillment_delivery']")

    assert is_nil(
             Repo.get_by!(Delivest.Identity.Branch.BranchInfo, branch_id: branch.id).latitude
           )
  end

  defp set_legacy_fulfillment_field(branch, field) do
    Ecto.Adapters.SQL.query!(
      Repo,
      "UPDATE branch_info SET fulfillment = jsonb_set(fulfillment, ARRAY[$2]::text[], 'null'::jsonb, true) WHERE branch_id::text = $1",
      [branch.id, field]
    )
  end

  test "without the map the point is typed in", %{conn: conn} do
    insert(:branch, slug: "typed")

    {:ok, lv, html} = live(conn, ~p"/staff/branches/typed/edit/location")
    refute html =~ "branch-location-map"

    lv
    |> form("#branch-form", branch_form: %{latitude: "55.75", longitude: "37.61"})
    |> render_submit()

    assert %{latitude: 55.75} =
             Repo.get_by!(Branch, slug: "typed") |> Repo.preload(:info) |> Map.get(:info)
  end

  test "creating a pickup board link and confirming its replacement", %{conn: conn} do
    branch =
      insert(:branch,
        slug: "board",
        name: "Family restaurant in the North-West pavilion with a very long branch name"
      )

    Repo.insert!(%Branch.BranchInfo{
      branch_id: branch.id,
      city: "Moscow",
      address: "Moscow, Long Street 12, entrance 4"
    })

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/board/edit/board")
    refute has_element?(lv, "#board-url")

    lv |> element("#board-reset") |> render_click()

    first_link = lv |> element("#board-url") |> render()
    assert first_link =~ "/board/"

    lv |> element("#board-reset") |> render_click()
    assert has_element?(lv, "#board-reset-dialog p", branch.name)
    assert has_element?(lv, "#board-reset-dialog p", "Moscow, Long Street 12, entrance 4")
    refute has_element?(lv, "#board-reset-dialog p", "Moscow, Moscow")
    lv |> element("#board-reset-dialog button[phx-click='cancel_board_reset']") |> render_click()
    assert lv |> element("#board-url") |> render() == first_link

    lv |> element("#board-reset") |> render_click()
    lv |> element("#board-reset-dialog button[phx-click='reset_board_token']") |> render_click()
    refute has_element?(lv, "#board-reset-dialog")
    refute lv |> element("#board-url") |> render() == first_link
  end

  test "unknown branch goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/staff/branches"}}} =
             live(conn, ~p"/staff/branches/missing/edit")
  end

  test "a special day is added, listed and removed", %{conn: conn} do
    insert(:branch, slug: "holidays")
    date = Date.to_iso8601(Date.add(Date.utc_today(), 10))

    {:ok, lv, _html} = live(conn, ~p"/staff/branches/holidays/edit/hours")

    lv
    |> form("#special-hours-form", %{"date" => date, "open" => "10:00", "close" => "18:00"})
    |> render_submit()

    assert has_element?(lv, "#special-day-#{date}", "10:00")

    lv |> element("#special-day-#{date} button") |> render_click()
    refute has_element?(lv, "#special-day-#{date}")
  end

  test "fulfillment settings save independently and allow all methods off", %{conn: conn} do
    branch = insert(:branch, slug: "methods")

    for attrs <- [
          %{delivery: "false", pickup: "false", dine_in: "true"},
          %{delivery: "false", pickup: "false", dine_in: "false"}
        ] do
      {:ok, lv, _} = live(conn, ~p"/staff/branches/methods/edit/fulfillment")
      assert has_element?(lv, "input[name='branch_form[fulfillment][delivery]']")

      assert {:error, {:live_redirect, %{to: "/staff/branches/methods/edit"}}} =
               lv |> form("#branch-form", branch_form: %{fulfillment: attrs}) |> render_submit()

      settings =
        Repo.get_by!(Delivest.Identity.Branch.BranchInfo, branch_id: branch.id).fulfillment

      assert settings.delivery == false
      assert settings.pickup == false
      assert settings.dine_in == (attrs.dine_in == "true")
    end
  end

  test "staff can disable and restore customer cancellation for one branch", %{conn: conn} do
    branch = insert(:branch, slug: "cancel-setting")
    other = insert(:branch, slug: "other-cancel-setting")
    Repo.insert!(%Delivest.Identity.Branch.BranchInfo{branch_id: other.id})

    for {value, expected} <- [{"false", false}, {"true", true}] do
      {:ok, lv, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/cancellation")
      assert has_element?(lv, "input[name='branch_form[fulfillment][client_cancellation]']")

      assert {:error, {:live_redirect, _}} =
               lv
               |> form("#branch-form", branch_form: %{fulfillment: %{client_cancellation: value}})
               |> render_submit()

      {:ok, reloaded, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit/cancellation")

      assert has_element?(
               reloaded,
               "input[name='branch_form[fulfillment][client_cancellation]'][type='checkbox']"
             )

      assert Repo.get_by!(Delivest.Identity.Branch.BranchInfo, branch_id: branch.id).fulfillment.client_cancellation ==
               expected

      assert Repo.get_by!(Delivest.Identity.Branch.BranchInfo, branch_id: other.id).fulfillment.client_cancellation
    end
  end

  test "branch overview hides delivery without scoped permission", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read", "branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id})
    {:ok, lv, _} = live(conn, ~p"/staff/branches/#{branch.slug}/edit")
    refute has_element?(lv, "#branch-delivery-card")
  end
end
