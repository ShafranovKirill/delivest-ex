defmodule Delivest.Integrations.Crm.StopSyncTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.{BranchSettings, StopSync}
  alias Delivest.Integrations.Crm
  alias Delivest.Integrations.Frontpad
  alias Delivest.Net.Stops

  defp branch(sync_stops?) do
    branch = insert(:branch, is_active: true)

    crm = %BranchSettings{
      enabled: true,
      provider: :frontpad,
      frontpad: %Frontpad.Settings{api_key: "key-#{branch.id}", sync_stops: sync_stops?}
    }

    info = Repo.insert!(%BranchInfo{branch_id: branch.id, crm: crm})
    {branch, info}
  end

  defp stub_stops(response),
    do: Req.Test.stub(Delivest.HTTP.Client, &Req.Test.json(&1, response))

  defp stops(ids),
    do: %{
      "result" => "success",
      "product_id" => Map.new(Enum.with_index(ids), fn {id, i} -> {to_string(i), id} end)
    }

  test "linked crm stops reach the branch and unlinked ones are reported" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, name: "Soup", external_id: "101")
    tea = insert_branch_product(branch.id, name: "Tea", external_id: "tea-102")

    stub_stops(stops([101, "tea-102", "999"]))

    assert {:ok, %{stopped: 2, unlinked: ["999"]}} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id, tea.id])
    assert %{unlinked: ["999"]} = StopSync.last(branch.id)
  end

  test "an empty stop list clears previous crm stops" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [soup.id])

    stub_stops(%{"result" => "success", "description" => "no_stops"})

    assert {:ok, %{stopped: 0}} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new()
    assert %DateTime{} = StopSync.last(branch.id).synced_at

    stub_stops(stops(["101"]))
    assert {:ok, %{stopped: 1}} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
  end

  test "rolled back stop sync leaves the committed cache snapshot in place" do
    {branch, _info} = branch(true)
    insert_branch_product(branch.id, external_id: "101")
    stub_stops(stops(["101"]))
    assert {:ok, first} = StopSync.sync(branch.id)

    stub_stops(stops([]))

    assert {:error, :abort} =
             Repo.transaction(fn ->
               assert {:ok, %{stopped: 0}} = StopSync.sync(branch.id)
               assert StopSync.last(branch.id) == first
               Repo.rollback(:abort)
             end)

    assert StopSync.last(branch.id) == first
  end

  test "malformed stop responses preserve the last successful snapshot" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, external_id: "101")
    stub_stops(stops(["101"]))
    assert {:ok, last} = StopSync.sync(branch.id)

    for malformed <- [
          %{"result" => "success"},
          %{"result" => "success", "product_id" => "101"},
          %{"result" => "success", "product_id" => %{"0" => nil}},
          %{"result" => "success", "product_id" => ["101", %{"bad" => true}]},
          %{"result" => "success", "product_id" => ["101", " "]},
          %{"result" => "success", "product_id" => ["101", "invalid\tcode"]},
          %{"result" => "success", "product_id" => %{"error" => "101"}},
          %{"result" => "success", "error" => "no_stops", "product_id" => ["101"]}
        ] do
      stub_stops(malformed)
      assert {:error, {:unexpected_response, _}} = StopSync.sync(branch.id)
      assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
      assert StopSync.last(branch.id) == last
    end

    for explicitly_empty <- [[], %{}] do
      stub_stops(stops(["101"]))
      assert {:ok, %{stopped: 1}} = StopSync.sync(branch.id)
      stub_stops(%{"result" => "success", "product_id" => explicitly_empty})
      assert {:ok, %{stopped: 0}} = StopSync.sync(branch.id)
      assert Enum.empty?(Stops.stopped_ids(branch.id))
    end
  end

  test "a late snapshot cannot overwrite a more recent successful snapshot" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, external_id: "101")

    older = start_sync(branch.id)
    newer = start_sync(branch.id)

    assert {:ok, last} = complete_sync(newer, stops(["101"]))
    assert {:ok, _} = complete_sync(older, %{"result" => "success", "description" => "no_stops"})
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
    assert StopSync.last(branch.id) == last
  end

  test "both snapshots can apply when responses arrive in request order" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, external_id: "101")
    tea = insert_branch_product(branch.id, external_id: "102")

    older = start_sync(branch.id)
    newer = start_sync(branch.id)

    assert {:ok, %{stopped: 1}} = complete_sync(older, stops(["101"]))
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
    assert {:ok, %{stopped: 1}} = complete_sync(newer, stops(["102"]))
    assert Stops.stopped_ids(branch.id) == MapSet.new([tea.id])
  end

  test "a successful unchanged snapshot supersedes older requests, even after an invalid reply" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [soup.id])

    older = start_sync(branch.id)
    newer = start_sync(branch.id)
    invalid = start_sync(branch.id)

    assert {:error, {:unexpected_response, _}} =
             complete_sync(invalid, %{"result" => "success"})

    assert {:ok, last} = complete_sync(newer, stops(["101"]))
    assert {:ok, _} = complete_sync(older, stops([]))
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
    assert StopSync.last(branch.id) == last
  end

  defp start_sync(branch_id) do
    owner = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(owner, {:request_waiting, self()})

      receive do
        {:stop_response, response} -> Req.Test.json(conn, response)
      after
        5_000 -> flunk("test did not release Frontpad request")
      end
    end)

    task =
      Task.async(fn ->
        receive do
          :start -> StopSync.sync(branch_id)
        end
      end)

    :ok = Req.Test.allow(Delivest.HTTP.Client, self(), task.pid)
    send(task.pid, :start)
    assert_receive {:request_waiting, pid}, 5_000
    assert pid == task.pid
    task
  end

  defp complete_sync(task, response) do
    send(task.pid, {:stop_response, response})
    Task.await(task)
  end

  test "a failing crm keeps the last known stops" do
    {branch, _info} = branch(true)
    soup = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [soup.id])

    stub_stops(%{"result" => "error", "error" => "requests_limit"})

    assert {:error, {:frontpad, "requests_limit"}} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
  end

  test "turning the option off removes crm stops" do
    {branch, _info} = branch(false)
    soup = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [soup.id])

    assert {:ok, :disabled} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new()
  end

  test "read-only staff cannot sync stops through the facade" do
    {branch, _info} = branch(true)
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    soup = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [soup.id])
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(test_pid, :stops_requested)
      Req.Test.json(conn, stops([]))
    end)

    assert {:error, :forbidden} = StopSync.sync(staff, branch.id)
    refute_received :stops_requested
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
  end

  test "staff cannot sync another branch through the facade" do
    {own_branch, _} = branch(true)
    {other_branch, _} = branch(true)
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.update"]))
    insert(:staff_branch, staff: staff, branch: own_branch)
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(test_pid, :stops_requested)
      Req.Test.json(conn, stops([]))
    end)

    assert {:error, :forbidden} = StopSync.sync(staff, other_branch.id)
    refute_received :stops_requested
  end

  test "staff grant revoked during the provider request prevents stop writes" do
    {branch, _info} = branch(true)
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.update"]))
    grant = insert(:staff_branch, staff: staff, branch: branch)
    soup = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [soup.id])

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      Repo.delete!(grant)
      Req.Test.json(conn, stops([]))
    end)

    assert {:error, :forbidden} = StopSync.sync(staff, branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new([soup.id])
  end

  test "a response arriving after Frontpad sync is disabled cannot restore old stops" do
    {branch, _info} = branch(true)
    product = insert_branch_product(branch.id, external_id: "101")
    {:ok, _} = Stops.replace_external(branch.id, :frontpad, [product.id])
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert {:ok, _} =
               Crm.update_branch_settings(staff, branch.id, %{
                 "enabled" => true,
                 "provider" => "frontpad",
                 "frontpad" => %{"sync_stops" => false}
               })

      Req.Test.json(conn, stops(["101"]))
    end)

    assert {:ok, :disabled} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new()
  end

  test "a response from an old Frontpad key is discarded" do
    {branch, _info} = branch(true)
    insert_branch_product(branch.id, external_id: "101")
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert {:ok, _} =
               Crm.update_branch_settings(staff, branch.id, %{
                 "enabled" => true,
                 "provider" => "frontpad",
                 "frontpad" => %{"api_key" => "new-key", "sync_stops" => true}
               })

      Req.Test.json(conn, stops(["101"]))
    end)

    assert {:error, :settings_changed} = StopSync.sync(branch.id)
    assert Stops.stopped_ids(branch.id) == MapSet.new()
  end
end
