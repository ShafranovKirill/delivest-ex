defmodule DelivestWeb.Staff.StaffBranchPreferenceTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory
  import Ecto.Query
  alias Delivest.Identity.{Staff, StaffBranch}
  alias Delivest.Identity
  alias Delivest.Repo

  setup do
    first = insert(:branch)
    second = insert(:branch)
    role = insert(:role, permissions: ["branches.read", "branches.update"])
    staff = insert(:staff, role: role)
    other = insert(:staff, role: role)

    for actor <- [staff, other], branch <- [first, second] do
      insert(:staff_branch, staff: actor, branch: branch)
    end

    %{first: first, second: second, staff: staff, other: other}
  end

  test "selection follows an actor across sessions and stale cookies cannot override it", ctx do
    %{conn: conn, first: first, second: second, staff: staff, other: other} = ctx

    selected =
      conn
      |> init_test_session(%{"staff_id" => staff.id})
      |> get("/staff/branches/select/#{second.id}")

    assert redirected_to(selected) == "/staff/b/#{second.slug}/dashboard"
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == second.id

    second_device =
      conn |> recycle() |> init_test_session(%{"staff_id" => staff.id}) |> get("/staff")

    assert redirected_to(second_device) == "/staff/b/#{second.slug}/dashboard"
    assert get_session(second_device, :active_branch_id) == second.id

    stale_cookie =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => staff.id, "active_branch_id" => first.id})
      |> get("/staff")

    assert redirected_to(stale_cookie) == "/staff/b/#{second.slug}/dashboard"
    assert get_session(stale_cookie, :active_branch_id) == second.id

    shared_device =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => other.id, "active_branch_id" => second.id})
      |> get("/staff")

    fallback = Enum.min_by([first, second], &{String.downcase(&1.name), &1.id})
    assert redirected_to(shared_device) == "/staff/b/#{fallback.slug}/dashboard"
    assert get_session(shared_device, :active_branch_id) == fallback.id
    assert Repo.get!(Staff, other.id).last_selected_branch_id == nil
  end

  test "invalid destination and network selection do not alter preference", ctx do
    %{conn: conn, first: first, second: second, staff: staff} = ctx

    conn
    |> init_test_session(%{"staff_id" => staff.id})
    |> get("/staff/branches/select/#{first.id}")

    invalid =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => staff.id})
      |> get("/staff/branches/select/#{second.id}?to=/invalid")

    assert redirected_to(invalid) == "/staff/branches/select"

    denied_network =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => staff.id})
      |> get("/staff/branches/all")

    assert redirected_to(denied_network) == "/staff/branches/select"
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == first.id

    role = Repo.get!(Delivest.Identity.Role, staff.role_id)

    role
    |> Ecto.Changeset.change(permissions: role.permissions ++ ["franchise.read"])
    |> Repo.update!()

    Cachex.del(:staff_cache, staff.id)

    network =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => staff.id})
      |> get("/staff/branches/all")

    assert redirected_to(network) == "/staff/network"
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == first.id
  end

  test "direct branch URL and cancelled network transition leave the preference alone", ctx do
    %{conn: conn, first: first, second: second, staff: staff} = ctx

    conn
    |> init_test_session(%{"staff_id" => staff.id})
    |> get("/staff/branches/select/#{first.id}")

    conn
    |> recycle()
    |> init_test_session(%{"staff_id" => staff.id})
    |> get("/staff/b/#{second.slug}/dashboard")

    choice =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => staff.id})
      |> get("/staff/branches/select/#{second.id}?from=/staff/roles")

    assert redirected_to(choice) == "/staff/roles"
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == first.id
  end

  test "domain save rejects revoked assignment even with a stale actor", ctx do
    %{first: first, staff: staff} = ctx
    stale_actor = Repo.preload(staff, [:role, :branches])

    Repo.delete_all(
      from(sb in StaffBranch, where: sb.staff_id == ^staff.id and sb.branch_id == ^first.id)
    )

    assert {:error, :forbidden} = Identity.save_last_selected_branch(stale_actor, first)
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == nil
  end

  test "foreign and revoked preferences are never restored", ctx do
    %{conn: conn, first: first, second: second, staff: staff} = ctx
    foreign = insert(:branch)

    denied =
      conn
      |> init_test_session(%{"staff_id" => staff.id})
      |> get("/staff/branches/select/#{foreign.id}")

    assert redirected_to(denied) == "/staff/branches/select"
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == nil

    conn
    |> recycle()
    |> init_test_session(%{"staff_id" => staff.id})
    |> get("/staff/branches/select/#{second.id}")

    Repo.delete_all(
      from(sb in StaffBranch, where: sb.staff_id == ^staff.id and sb.branch_id == ^second.id)
    )

    restored =
      conn
      |> recycle()
      |> init_test_session(%{"staff_id" => staff.id, "active_branch_id" => second.id})
      |> get("/staff")

    assert redirected_to(restored) == "/staff/b/#{first.slug}/dashboard"
    assert get_session(restored, :active_branch_id) == first.id
    assert Repo.get!(Staff, staff.id).last_selected_branch_id == second.id
  end

  test "working branch falls back by name and id, then disappears with no grants", ctx do
    %{conn: conn, staff: staff, first: first, second: second} = ctx

    renamed = [
      Repo.update!(Ecto.Changeset.change(first, name: "Zulu")),
      Repo.update!(Ecto.Changeset.change(second, name: "Alpha"))
    ]

    expected = Enum.min_by(renamed, &{String.downcase(&1.name), &1.id})

    fresh_staff = Staff |> Repo.get!(staff.id) |> Repo.preload([:role, :branches], force: true)
    assert DelivestWeb.Hooks.StaffActiveBranch.working_branch(fresh_staff).id == expected.id

    Repo.delete_all(from(sb in StaffBranch, where: sb.staff_id == ^staff.id))
    Cachex.del(:staff_cache, staff.id)
    fresh_staff = Staff |> Repo.get!(staff.id) |> Repo.preload([:role, :branches], force: true)
    assert DelivestWeb.Hooks.StaffActiveBranch.working_branch(fresh_staff) == nil

    denied = conn |> init_test_session(%{"staff_id" => staff.id}) |> get("/staff")
    assert redirected_to(denied) == "/staff/branches/select"
  end

  test "logging in as another actor clears the previous session branch", ctx do
    %{conn: conn, first: first, staff: staff, other: other} = ctx

    response =
      conn
      |> init_test_session(%{"staff_id" => staff.id, "active_branch_id" => first.id})
      |> post("/staff/auth/log_in", %{
        "user" => %{"login" => other.login, "password" => "Q1w2e3r4t5!"}
      })

    assert redirected_to(response) == "/staff"
    assert get_session(response, :staff_id) == other.id
    assert get_session(response, :active_branch_id) == nil
  end
end
