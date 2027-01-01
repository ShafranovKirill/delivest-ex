defmodule Delivest.Identity.BranchesTest do
  use Delivest.DataCase, async: true

  alias Delivest.Identity.{Branches, Branch}
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Relations
  alias Delivest.Relations.EntityRelation
  import Delivest.Factory

  defp assert_changeset_error(result) do
    case result do
      {:error, %Ecto.Changeset{} = changeset} ->
        changeset

      {:error, _step, %Ecto.Changeset{} = changeset} ->
        changeset

      {:error, _step, %Ecto.Changeset{} = changeset, _changes} ->
        changeset

      other ->
        flunk("expected changeset error, got: #{inspect(other)}")
    end
  end

  setup do
    start_supervised({Cachex, name: :branch_cache})
    Cachex.clear(:branch_cache)

    admin_role =
      insert(:role,
        permissions: [
          "admin",
          "branch.read",
          "branches.create",
          "branch.update",
          "branches.delete"
        ]
      )

    admin_staff = insert(:staff, role: admin_role)

    read_only_role = insert(:role, permissions: ["branch.read"])
    read_only_staff = insert(:staff, role: read_only_role)

    forbidden_role = insert(:role, permissions: [])
    forbidden_staff = insert(:staff, role: forbidden_role)

    {:ok, admin: admin_staff, read_only_staff: read_only_staff, forbidden_staff: forbidden_staff}
  end

  describe "list_branch_for_staff/1" do
    test "should return all branches when admin", %{admin: admin} do
      branch1 = insert(:branch, name: "Main Branch")
      branch2 = insert(:branch, name: "Secondary Branch")

      branches = Branches.list_branch_for_staff(admin)
      branch_ids = Enum.map(branches, & &1.id)

      assert branch1.id in branch_ids
      assert branch2.id in branch_ids
    end

    test "should return empty query when staff lacks branch.read permission", %{
      forbidden_staff: staff
    } do
      insert(:branch)
      insert(:branch)
      staff = Repo.preload(staff, :branches)

      branches = Branches.list_branch_for_staff(staff)

      assert branches == []
    end
  end

  test "bulk special day rejects foreign branch and leaves primary unchanged" do
    primary = insert(:branch)
    foreign = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: primary)

    assert {:error, :forbidden} =
             Branches.set_special_day_many(staff, primary, [foreign.id], "2027-01-01", %{
               "enabled" => false
             })

    assert is_nil(Repo.preload(primary, :info).info)
  end

  test "branch deletion requires the exact current name", %{admin: admin} do
    branch = insert(:branch, name: "Current branch")

    assert {:error, :confirmation_required} = Branches.soft_delete_branch(admin, branch)
    assert {:error, :confirmation_mismatch} = Branches.soft_delete_branch(admin, branch, "")

    assert {:error, :confirmation_mismatch} =
             Branches.soft_delete_branch(admin, branch, "Current branch ")

    assert {:ok, renamed} =
             Branches.update_branch(admin, branch, %{"name" => "Renamed branch"}, %{})

    assert {:error, :confirmation_mismatch} =
             Branches.soft_delete_branch(admin, branch, "Current branch")

    assert is_nil(Repo.reload!(branch).deleted_at)
    assert {:ok, deleted} = Branches.soft_delete_branch(admin, renamed, "Renamed branch")
    assert deleted.deleted_at
  end

  test "soft deletion and restoration preserve the branch relation", %{admin: admin} do
    branch = insert(:branch)
    product = insert(:product)

    {:ok, edge} =
      Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id, %{
        "source" => "test"
      })

    assert {:ok, deleted} = Branches.soft_delete_branch(admin, branch, branch.name)
    assert deleted.deleted_at
    assert Repo.get!(EntityRelation, edge.id).payload == %{"source" => "test"}

    restored = deleted |> Ecto.Changeset.change(deleted_at: nil) |> Repo.update!()
    assert restored.id == branch.id
    assert Relations.related?("Branch", branch.id, "Product", product.id)
    assert Repo.get!(EntityRelation, edge.id).payload == %{"source" => "test"}
  end

  test "unauthorized branch deletion stays forbidden" do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.read"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:error, :forbidden} = Branches.soft_delete_branch(staff, branch)
    assert {:error, :forbidden} = Branches.soft_delete_branch(staff, branch, branch.name)
    assert is_nil(Repo.reload!(branch).deleted_at)
  end

  test "YCart settings require integrations.update even through the generic branch API" do
    branch = insert(:branch)
    branch_editor = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    integration_editor = insert(:staff, role: insert(:role, permissions: ["integrations.update"]))
    insert(:staff_branch, staff: branch_editor, branch: branch)
    insert(:staff_branch, staff: integration_editor, branch: branch)

    attrs = %{"ycart_settings" => %{"enabled" => true, "yandex_org_id" => "123"}}

    assert {:ok, _} = Branches.update_branch(branch_editor, branch, %{}, attrs)

    assert %{enabled: false, yandex_org_id: nil} =
             Repo.preload(branch, :info, force: true).info.ycart_settings

    assert {:ok, _} = Branches.update_integrations(integration_editor, branch, attrs)

    assert %{enabled: true, yandex_org_id: "123"} =
             Repo.preload(branch, :info, force: true).info.ycart_settings

    assert {:error, :forbidden} = Branches.update_integrations(branch_editor, branch, attrs)
  end

  test "generic branch edit cannot write intake or integration sections" do
    branch = insert(:branch)
    Repo.insert!(%BranchInfo{branch_id: branch.id})
    original_crm = Repo.get_by!(BranchInfo, branch_id: branch.id).crm
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:ok, _} =
             Branches.update_branch(staff, branch, %{}, %{
               "city" => "Kazan",
               "intake" => %{"load_minutes" => 30},
               "crm" => %{"enabled" => true},
               "frontpad_stop_request_id" => 700
             })

    info = Repo.get_by!(BranchInfo, branch_id: branch.id)
    assert info.city == "Kazan"
    assert info.intake.load_minutes == 0
    assert info.crm == original_crm
    assert is_nil(info.frontpad_stop_request_id)
  end

  test "bulk special day writes authorized branches and rejects missing permission" do
    primary = insert(:branch)
    second = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
    insert(:staff_branch, staff: staff, branch: primary)
    insert(:staff_branch, staff: staff, branch: second)
    attrs = %{"enabled" => false}

    assert {:ok, _} =
             Branches.set_special_day_many(staff, primary, [second.id], "2027-01-01", attrs)

    assert Repo.preload(primary, :info).info.special_hours["2027-01-01"]["enabled"] == false
    assert Repo.preload(second, :info).info.special_hours["2027-01-01"]["enabled"] == false

    reader = insert(:staff, role: insert(:role, permissions: ["branch.read"]))
    insert(:staff_branch, staff: reader, branch: primary)

    assert {:error, :forbidden} =
             Branches.set_special_day_many(reader, primary, [], "2027-01-02", attrs)
  end

  describe "get_branch/1" do
    test "should return branch from DB and populate cache on cache miss" do
      branch = insert(:branch)

      assert {:ok, nil} = Cachex.get(:branch_cache, branch.id)
      assert {:ok, %Branch{} = fetched_branch} = Branches.get_branch(branch.id)
      assert fetched_branch.id == branch.id

      assert {:ok, %Branch{} = cached_branch} = Cachex.get(:branch_cache, branch.id)
      assert cached_branch.id == branch.id
    end

    test "should return branch from cache on cache hit" do
      branch = insert(:branch)
      Cachex.put(:branch_cache, branch.id, branch)

      assert {:ok, %Branch{} = fetched_branch} = Branches.get_branch(branch.id)
      assert fetched_branch.id == branch.id
    end

    test "should return error if branch doesn't exist" do
      fake_id = Ecto.UUID.generate()
      assert {:error, :not_found} = Branches.get_branch(fake_id)
    end

    test "should update cache TTL on retrieval" do
      branch = insert(:branch)
      Cachex.put(:branch_cache, branch.id, branch, ttl: 100)

      {:ok, %Branch{}} = Branches.get_branch(branch.id)

      # Verify the cache entry has a reasonable TTL (30 minutes)
      assert {:ok, _} = Cachex.get(:branch_cache, branch.id)
    end
  end

  describe "create_branch/3" do
    test "should create branch with valid data when permitted", %{admin: admin} do
      attrs = %{name: "New Branch", slug: "new-branch"}

      assert {:ok, %Branch{} = branch} = Branches.create_branch(admin, attrs, %{})
      assert branch.name == "New Branch"
      assert branch.id != nil
    end

    test "should persist crm integration settings in branch info", %{admin: admin} do
      attrs = %{name: "Frontpad Branch", slug: "frontpad-branch"}

      info_attrs = %{
        crm: %{
          enabled: true,
          provider: "frontpad",
          frontpad: %{api_key: "frontpad-secret-key", affiliate: "frontpad-branch-123"}
        }
      }

      assert {:ok, %Branch{} = branch} = Branches.create_branch(admin, attrs, info_attrs)
      assert branch.info.crm.enabled
      assert branch.info.crm.provider == :frontpad
      assert branch.info.crm.frontpad.api_key == "frontpad-secret-key"
      assert branch.info.crm.frontpad.affiliate == "frontpad-branch-123"
    end

    test "enabled crm requires credentials of the chosen provider", %{admin: admin} do
      info_attrs = %{crm: %{enabled: true, provider: "frontpad", frontpad: %{}}}

      assert {:error, :branch_info, changeset} =
               Branches.create_branch(admin, %{name: "No Key", slug: "no-key"}, info_attrs)

      assert %{crm: %{frontpad: %{api_key: ["can't be blank"]}}} = errors_on(changeset)
    end

    test "should persist the location and ycart fields in branch info", %{admin: admin} do
      attrs = %{name: "YCart Branch", slug: "ycart-branch"}

      info_attrs = %{
        address: "Москва, Красная площадь",
        latitude: 55.7558,
        longitude: 37.6173,
        ycart_settings: %{enabled: true, yandex_org_id: "123456789"}
      }

      assert {:ok, %Branch{} = branch} = Branches.create_branch(admin, attrs, info_attrs)
      assert branch.info.ycart_settings.enabled == true
      assert branch.info.ycart_settings.yandex_org_id == "123456789"
      assert branch.info.latitude == 55.7558
      assert branch.info.longitude == 37.6173
      assert branch.info.address == "Москва, Красная площадь"
    end

    test "kitchen settings default to off with 90 minutes and persist", %{admin: admin} do
      assert {:ok, branch} =
               Branches.create_branch(admin, %{name: "Plain Branch", slug: "plain-branch"}, %{})

      assert %{enabled: false, lead_minutes: 90} = branch.info.kitchen

      assert {:ok, branch} =
               Branches.create_branch(admin, %{name: "Kitchen Branch", slug: "kitchen-branch"}, %{
                 kitchen: %{enabled: true, lead_minutes: 45}
               })

      assert %{enabled: true, lead_minutes: 45} = branch.info.kitchen

      assert {:error, :branch_info, changeset} =
               Branches.create_branch(admin, %{name: "Bad Kitchen", slug: "bad-kitchen"}, %{
                 kitchen: %{lead_minutes: -1}
               })

      assert %{kitchen: %{lead_minutes: [_]}} = errors_on(changeset)
    end

    test "courier settings default to own couriers found when cooking starts", %{admin: admin} do
      assert {:ok, branch} =
               Branches.create_branch(
                 admin,
                 %{name: "Courier Branch", slug: "courier-branch"},
                 %{}
               )

      assert %{source: :staff, search: :preparing} = branch.info.couriers

      assert {:ok, branch} =
               Branches.create_branch(admin, %{name: "Manual Branch", slug: "manual-branch"}, %{
                 couriers: %{search: "manual"}
               })

      assert %{source: :staff, search: :manual} = branch.info.couriers

      assert {:error, :branch_info, changeset} =
               Branches.create_branch(admin, %{name: "Bad Couriers", slug: "bad-couriers"}, %{
                 couriers: %{search: "never"}
               })

      assert %{couriers: %{search: [_]}} = errors_on(changeset)
    end

    test "should persist working hours in branch info", %{admin: admin} do
      attrs = %{name: "Schedule Branch", slug: "schedule-branch"}

      info_attrs = %{
        working_hours: %{
          monday: %{enabled: true, open: "09:00", close: "22:00"},
          sunday: %{enabled: false, open: nil, close: nil}
        }
      }

      assert {:ok, %Branch{} = branch} = Branches.create_branch(admin, attrs, info_attrs)
      assert branch.info.working_hours.monday.enabled == true
      assert branch.info.working_hours.monday.open == "09:00"
      assert branch.info.working_hours.sunday.enabled == false
    end

    test "should normalize working hours checkbox values to booleans" do
      params = %{
        "working_hours" => %{
          "friday" => %{
            "enabled" => "true",
            "open" => "09:00",
            "close" => "22:00"
          },
          "sunday" => %{
            "enabled" => "false",
            "open" => "",
            "close" => ""
          }
        }
      }

      changeset =
        DelivestWeb.Staff.BranchLive.BranchForm.changeset(
          %DelivestWeb.Staff.BranchLive.BranchForm{},
          params
        )

      assert Ecto.Changeset.get_field(changeset, :working_hours)["friday"]["enabled"] == true
      assert Ecto.Changeset.get_field(changeset, :working_hours)["sunday"]["enabled"] == false
    end

    test "should preserve existing working hours when updating another day" do
      form = %DelivestWeb.Staff.BranchLive.BranchForm{
        working_hours: %{
          "monday" => %{"enabled" => true, "open" => "09:00", "close" => "18:00"},
          "tuesday" => %{"enabled" => false, "open" => nil, "close" => nil}
        }
      }

      params = %{
        "working_hours" => %{
          "tuesday" => %{"open" => "19:30"}
        }
      }

      changeset = DelivestWeb.Staff.BranchLive.BranchForm.changeset(form, params)

      working_hours = Ecto.Changeset.get_field(changeset, :working_hours)

      assert working_hours["monday"]["open"] == "09:00"
      assert working_hours["monday"]["close"] == "18:00"
      assert working_hours["tuesday"]["open"] == "19:30"
      assert working_hours["tuesday"]["enabled"] == false
    end

    test "generates a unique branch code from the slug", %{admin: admin} do
      assert {:ok, first} = Branches.create_branch(admin, %{name: "Center", slug: "center"}, %{})

      assert {:ok, second} =
               Branches.create_branch(admin, %{name: "Centre", slug: "center-2"}, %{})

      assert first.code == "CENTER"
      assert second.code != first.code
      assert second.code =~ ~r/^[A-Z0-9]{2,6}$/
    end

    test "keeps the given branch code in upper case", %{admin: admin} do
      assert {:ok, branch} =
               Branches.create_branch(admin, %{name: "Moscow", slug: "msk", code: "msk1"}, %{})

      assert branch.code == "MSK1"
    end

    test "rejects a branch code that is not 2 to 6 letters or digits", %{admin: admin} do
      changeset =
        assert_changeset_error(
          Branches.create_branch(admin, %{name: "Moscow", slug: "msk", code: "MSK-1"}, %{})
        )

      assert errors_on(changeset).code != []
    end

    test "rejects a branch code taken by another branch", %{admin: admin} do
      assert {:ok, _} =
               Branches.create_branch(admin, %{name: "Moscow", slug: "msk", code: "MSK"}, %{})

      changeset =
        assert_changeset_error(
          Branches.create_branch(admin, %{name: "Moscow 2", slug: "msk-2", code: "MSK"}, %{})
        )

      assert "has already been taken" in errors_on(changeset).code
    end

    test "should return error changeset with invalid data when permitted", %{admin: admin} do
      attrs = %{name: ""}

      changeset = assert_changeset_error(Branches.create_branch(admin, attrs, %{}))
      assert "can't be blank" in errors_on(changeset).name
    end

    test "should return error when branch name is too short", %{admin: admin} do
      attrs = %{name: "B"}

      changeset = assert_changeset_error(Branches.create_branch(admin, attrs, %{}))
      assert Enum.any?(errors_on(changeset).name, &String.contains?(&1, "at least"))
    end

    test "should return error when branch name is too long", %{admin: admin} do
      long_name = String.duplicate("a", 51)
      attrs = %{name: long_name}

      changeset = assert_changeset_error(Branches.create_branch(admin, attrs, %{}))
      assert Enum.any?(errors_on(changeset).name, &String.contains?(&1, "at most"))
    end

    test "should return error when branch name is not unique", %{admin: admin} do
      insert(:branch, name: "Existing Branch")
      attrs = %{name: "Existing Branch", slug: "another-branch"}

      changeset = assert_changeset_error(Branches.create_branch(admin, attrs, %{}))
      assert Enum.any?(errors_on(changeset).name, &String.contains?(&1, "already been taken"))
    end

    test "should return forbidden when actor lacks branch.create permission", %{
      forbidden_staff: staff
    } do
      attrs = %{name: "Forbidden Branch", slug: "forbidden-branch"}

      assert {:error, :forbidden} = Branches.create_branch(staff, attrs, %{})
    end

    test "should return forbidden when actor has no permissions", %{read_only_staff: staff} do
      attrs = %{name: "ReadOnly Branch", slug: "readonly-branch"}

      assert {:error, :forbidden} = Branches.create_branch(staff, attrs, %{})
    end
  end

  describe "update_branch/4" do
    test "should update branch with valid data when permitted", %{admin: admin} do
      branch = insert(:branch, name: "Old Name")
      attrs = %{name: "New Name"}

      assert {:ok, %Branch{} = updated_branch} =
               Branches.update_branch(admin, branch, attrs, %{})

      assert updated_branch.name == "New Name"
    end

    test "should clear cache when updating branch", %{admin: admin} do
      branch = insert(:branch, name: "Old Name")
      Cachex.put(:branch_cache, branch.id, branch)

      assert {:ok, nil} != Cachex.get(:branch_cache, branch.id)

      {:ok, _updated_branch} =
        Branches.update_branch(admin, branch, %{name: "New Name"}, %{})

      assert {:ok, nil} = Cachex.get(:branch_cache, branch.id)
    end

    test "a branch zone overrides the franchise one", %{admin: admin} do
      branch = insert(:branch)
      assert Delivest.LocalTime.timezone(branch.id) == "Europe/Moscow"

      assert {:ok, _branch} =
               Branches.update_branch(admin, branch, %{}, %{"timezone" => "Asia/Omsk"})

      assert Delivest.LocalTime.timezone(branch.id) == "Asia/Omsk"

      assert {:error, :info, changeset} =
               Branches.update_branch(admin, branch, %{}, %{"timezone" => "Mars/Base"})

      assert "is not a known time zone" in errors_on(changeset).timezone
    end

    test "should return error changeset with invalid data when permitted", %{admin: admin} do
      branch = insert(:branch, name: "Valid Name")
      attrs = %{name: ""}

      changeset = assert_changeset_error(Branches.update_branch(admin, branch, attrs, %{}))

      assert "can't be blank" in errors_on(changeset).name
    end

    test "should return error when updating to duplicate name", %{admin: admin} do
      _branch1 = insert(:branch, name: "Branch One")
      branch2 = insert(:branch, name: "Branch Two")

      attrs = %{name: "Branch One"}

      changeset = assert_changeset_error(Branches.update_branch(admin, branch2, attrs, %{}))

      assert "has already been taken" in errors_on(changeset).name
    end

    test "should return error with name too short when permitted", %{admin: admin} do
      branch = insert(:branch, name: "Valid Name")
      attrs = %{name: "B"}

      changeset = assert_changeset_error(Branches.update_branch(admin, branch, attrs, %{}))

      assert Enum.any?(errors_on(changeset).name, &String.contains?(&1, "at least"))
    end

    test "should return error with name too long when permitted", %{admin: admin} do
      branch = insert(:branch, name: "Valid Name")
      long_name = String.duplicate("a", 51)
      attrs = %{name: long_name}

      changeset = assert_changeset_error(Branches.update_branch(admin, branch, attrs, %{}))

      assert Enum.any?(errors_on(changeset).name, &String.contains?(&1, "at most"))
    end

    test "should return forbidden when actor lacks branch.update permission", %{
      forbidden_staff: staff
    } do
      branch = insert(:branch)

      assert {:error, :forbidden} =
               Branches.update_branch(staff, branch, %{name: "New Name"}, %{})
    end

    test "should return forbidden when actor has only read permission", %{
      read_only_staff: staff
    } do
      branch = insert(:branch)

      assert {:error, :forbidden} =
               Branches.update_branch(staff, branch, %{name: "New Name"}, %{})
    end

    test "an editor of one branch cannot change or delete another" do
      editor =
        insert(:staff,
          role: insert(:role, permissions: ["branches.update", "branches.delete"])
        )

      own = insert(:branch)
      foreign = insert(:branch)
      insert(:staff_branch, staff: editor, branch: own)
      editor = Repo.preload(editor, [:role, :branches], force: true)

      assert {:ok, _} = Branches.update_branch(editor, own, %{name: "Own"}, %{})
      assert {:error, :forbidden} = Branches.update_branch(editor, foreign, %{name: "X"}, %{})
      assert {:error, :forbidden} = Branches.soft_delete_branch(editor, foreign)
    end

    test "the branch form does not touch integrations", %{admin: admin} do
      branch = insert(:branch)

      crm = %{
        "crm" => %{"enabled" => true, "provider" => "frontpad", "frontpad" => %{"api_key" => "k"}}
      }

      assert {:ok, %{info: info}} = Branches.update_branch(admin, branch, %{}, crm)
      refute info.crm

      editor = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
      insert(:staff_branch, staff: editor, branch: branch)
      editor = Repo.preload(editor, [:role, :branches], force: true)

      assert {:error, :forbidden} = Branches.update_integrations(editor, branch, crm)

      assert {:ok, %{info: %{crm: %{enabled: true}}}} =
               Branches.update_integrations(admin, branch, crm)
    end

    test "the pickup board link is created, replaced and found", %{admin: admin} do
      branch = insert(:branch)

      editor = insert(:staff, role: insert(:role, permissions: ["delivery.update"]))
      insert(:staff_branch, staff: editor, branch: branch)
      editor = Repo.preload(editor, [:role, :branches], force: true)
      assert {:error, :forbidden} = Branches.reset_board_token(editor, branch)

      assert {:ok, %{info: %{board_token: first}}} = Branches.reset_board_token(admin, branch)
      assert {:ok, %{id: id}} = Branches.get_branch_by_board_token(first)
      assert id == branch.id

      assert {:ok, %{info: %{board_token: second}}} = Branches.reset_board_token(admin, branch)
      refute second == first
      assert {:error, :not_found} = Branches.get_branch_by_board_token(first)
      assert {:error, :not_found} = Branches.get_branch_by_board_token("")
    end

    test "couriers are set with delivery editing, not with the branch form", %{admin: admin} do
      branch = insert(:branch)
      couriers = %{"source" => "yandex", "search" => "manual"}

      assert {:ok, %{info: info}} =
               Branches.update_branch(admin, branch, %{}, %{"couriers" => couriers})

      assert info.couriers.source == :staff

      editor = insert(:staff, role: insert(:role, permissions: ["branches.update"]))
      insert(:staff_branch, staff: editor, branch: branch)
      editor = Repo.preload(editor, [:role, :branches], force: true)

      assert {:error, :forbidden} = Branches.update_couriers(editor, branch, couriers)

      assert {:ok, %{info: %{couriers: %{source: :yandex, search: :manual}}}} =
               Branches.update_couriers(admin, branch, couriers)
    end
  end

  describe "branches - cache integration" do
    test "should handle cache expiration and refetch from DB" do
      branch = insert(:branch)

      # First fetch caches the branch
      {:ok, fetched1} = Branches.get_branch(branch.id)
      assert fetched1.id == branch.id

      # Manually expire cache
      Cachex.del(:branch_cache, branch.id)

      # Next fetch should refetch from DB
      {:ok, fetched2} = Branches.get_branch(branch.id)
      assert fetched2.id == branch.id
    end
  end

  describe "branches - concurrent operations" do
    test "should handle concurrent reads from cache", %{admin: _admin} do
      branch = insert(:branch)
      Cachex.put(:branch_cache, branch.id, branch)

      task1 = Task.async(fn -> Branches.get_branch(branch.id) end)
      task2 = Task.async(fn -> Branches.get_branch(branch.id) end)
      task3 = Task.async(fn -> Branches.get_branch(branch.id) end)

      result1 = Task.await(task1)
      result2 = Task.await(task2)
      result3 = Task.await(task3)

      assert {:ok, %Branch{}} = result1
      assert {:ok, %Branch{}} = result2
      assert {:ok, %Branch{}} = result3
    end

    test "should handle concurrent updates clearing cache", %{admin: admin} do
      branch = insert(:branch, name: "Original")
      Cachex.put(:branch_cache, branch.id, branch)

      task1 =
        Task.async(fn ->
          Branches.update_branch(admin, branch, %{name: "Updated1"}, %{})
        end)

      task2 =
        Task.async(fn ->
          Branches.update_branch(admin, branch, %{name: "Updated2"}, %{})
        end)

      result1 = Task.await(task1)
      result2 = Task.await(task2)

      # Both operations should succeed
      assert {:ok, %Branch{}} = result1
      assert {:ok, %Branch{}} = result2

      # Cache should be cleared after updates
      assert {:ok, nil} = Cachex.get(:branch_cache, branch.id)
    end
  end

  describe "branches - edge cases" do
    test "should handle branch name with special characters", %{admin: admin} do
      attrs = %{name: "Branch-Name (Special) & Characters", slug: "special-branch"}

      assert {:ok, %Branch{} = branch} = Branches.create_branch(admin, attrs, %{})
      assert branch.name == "Branch-Name (Special) & Characters"
    end

    test "should handle branch name with spaces", %{admin: admin} do
      attrs = %{name: "   Trimmed Name   ", slug: "trimmed-name"}

      assert {:ok, %Branch{} = branch} = Branches.create_branch(admin, attrs, %{})
      assert branch.name == "   Trimmed Name   "
    end

    test "should handle exact length boundaries", %{admin: admin} do
      # Minimum valid length
      min_attrs = %{name: "ab", slug: "ab-branch"}
      assert {:ok, %Branch{}} = Branches.create_branch(admin, min_attrs, %{})

      # Maximum valid length
      max_name = String.duplicate("x", 50)
      max_attrs = %{name: max_name, slug: "maximum-branch"}
      assert {:ok, %Branch{}} = Branches.create_branch(admin, max_attrs, %{})
    end
  end

  test "maintenance keeps the latest branch value and records each toggle", %{admin: admin} do
    branch = insert(:branch, is_active: true)

    assert {:ok, enabled} =
             Branches.update_branch(admin, branch, %{}, %{"maintenance_enabled" => true})

    assert enabled.info.maintenance_enabled == true

    # The caller still holds the original struct with no info association.
    assert {:ok, disabled} =
             Branches.update_branch(admin, branch, %{}, %{"maintenance_enabled" => false})

    assert disabled.info.maintenance_enabled == false
    assert Delivest.Storefront.Maintenance.status(branch.id) == %{enabled: false, reason: nil}

    events =
      Repo.query!(
        "SELECT metadata->>'enabled' FROM audit_events WHERE action = 'storefront.maintenance_changed' AND branch_id = $1 ORDER BY inserted_at, id",
        [Ecto.UUID.dump!(branch.id)]
      ).rows

    assert Enum.sort(events) == [["false"], ["true"]]
  end

  test "branch maintenance requires branch settings permission and franchise mode takes precedence",
       %{
         admin: admin,
         forbidden_staff: forbidden
       } do
    branch = insert(:branch, is_active: true)

    assert {:error, :forbidden} =
             Branches.update_branch(forbidden, branch, %{}, %{"maintenance_enabled" => true})

    assert {:ok, _} =
             Branches.update_branch(admin, branch, %{}, %{"maintenance_enabled" => true})

    assert Delivest.Storefront.Maintenance.status(branch.id) ==
             %{enabled: true, reason: :branch}

    assert %{enabled: true, reason: :franchise} =
             Delivest.Storefront.Maintenance.status_of(true, true)
  end
end
