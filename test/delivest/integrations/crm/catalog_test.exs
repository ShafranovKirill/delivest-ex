defmodule Delivest.Integrations.Crm.CatalogTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.{BranchSettings, Catalog, CatalogSnapshot}
  alias Delivest.Integrations.{Frontpad, Iiko, Rkeeper}

  defp branch(api_key) do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{
        enabled: false,
        provider: :frontpad,
        frontpad: %Frontpad.Settings{api_key: api_key}
      }
    })

    branch
  end

  defp provider_branch(provider) do
    branch = insert(:branch)

    settings =
      case provider do
        :frontpad -> %Frontpad.Settings{api_key: Ecto.UUID.generate()}
        :iiko -> %Iiko.Settings{api_key: Ecto.UUID.generate(), organization_id: "org"}
        :rkeeper -> %Rkeeper.Settings{object_id: "42"}
      end

    crm = struct!(BranchSettings, [{provider, settings}, {:provider, provider}])
    Repo.insert!(%BranchInfo{branch_id: branch.id, crm: crm})
    branch.id
  end

  defp stub_provider_response(body) do
    Req.Test.stub(Delivest.HTTP.Client, fn
      %{request_path: path} = conn when path in ["/api/1/access_token", "/api/v2/access_token"] ->
        Req.Test.json(conn, %{"token" => "test"})

      conn ->
        Req.Test.json(conn, body)
    end)
  end

  for {provider, response, error_response} <- [
        {:frontpad,
         %{"result" => "success", "product_id" => ["1"], "name" => ["Soup"], "price" => [100]},
         %{"result" => "error", "error" => "invalid_secret"}},
        {:iiko,
         %{
           "products" => [
             %{
               "id" => "1",
               "name" => "Soup",
               "sizePrices" => [
                 %{"price" => %{"currentPrice" => 100}}
               ]
             }
           ]
         }, %{"errorDescription" => "provider error"}},
        {:rkeeper,
         %{"taskResponse" => %{"dishes" => [%{"id" => "1", "name" => "Soup", "price" => 100}]}},
         %{"error" => %{"desc" => "provider error"}}}
      ] do
    test "#{provider} catalog contract handles success, repeat, cooldown and failure" do
      provider = unquote(provider)
      branch_id = provider_branch(provider)
      stub_provider_response(unquote(Macro.escape(response)))

      expected = [%{external_id: "1", name: "Soup", price: 10_000}]
      assert {:ok, ^expected} = Catalog.fetch_current(branch_id, provider)
      assert {:ok, ^expected} = Catalog.fetch_current(branch_id, provider)
      assert {:ok, snapshot} = Catalog.refresh(branch_id, provider)

      assert {:error, {:too_early, _}} = Catalog.refresh(branch_id, provider)

      snapshot =
        snapshot
        |> Ecto.Changeset.change(checked_at: DateTime.add(DateTime.utc_now(:second), -3601))
        |> Repo.update!()

      stub_provider_response(unquote(Macro.escape(error_response)))
      assert {:error, _reason} = Catalog.refresh(branch_id, provider)
      assert Catalog.get_snapshot(branch_id, provider) == snapshot

      stub_provider_response(%{"result" => "success"})
      assert {:error, _reason} = Catalog.refresh(branch_id, provider)
      assert Catalog.get_snapshot(branch_id, provider) == snapshot
    end
  end

  test "an Rkeeper pending task leaves the saved catalog untouched" do
    branch_id = provider_branch(:rkeeper)
    stub_provider_response(%{"taskGuid" => "task-reference"})

    assert {:pending, "task-reference"} = Catalog.refresh(branch_id, :rkeeper)
    assert Catalog.get_snapshot(branch_id, :rkeeper) == nil
  end

  defp stub_catalog do
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(test_pid, :catalog_requested)

      Req.Test.json(conn, %{
        "result" => "success",
        "product_id" => %{"0" => "1", "1" => "2"},
        "name" => %{"0" => "Soup", "1" => "Pizza"},
        "price" => %{"0" => "100", "1" => "650"}
      })
    end)
  end

  test "refresh saves the catalog and the check compares it with the menu" do
    branch = branch("key-a")
    insert_branch_product(branch.id, name: "Soup", external_id: "1", price: 10_000)
    insert_branch_product(branch.id, name: "Pizza", external_id: "2", price: 60_000)
    insert_branch_product(branch.id, name: "Tea", external_id: "9", price: 5000)
    stub_catalog()

    assert {:ok, snapshot} = Catalog.refresh(branch.id, :frontpad)
    assert length(snapshot.products) == 2
    assert Catalog.get_snapshot(branch.id, :frontpad).id == snapshot.id

    assert [
             %{type: :price_mismatch, name: "Pizza", crm_price: 65_000},
             %{type: :missing_in_crm, name: "Tea"}
           ] = Enum.sort_by(Catalog.issues(branch.id, snapshot), & &1.name)
  end

  test "refresh accepts a catalog with list fields" do
    branch = branch("key-list")

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, %{
        "result" => "success",
        "product_id" => ["1", "2"],
        "name" => ["Soup", "Pizza"],
        "price" => ["100.00", 650]
      })
    end)

    assert {:ok, snapshot} = Catalog.refresh(branch.id, :frontpad)

    assert [
             %{"external_id" => "1", "name" => "Soup", "price" => 10_000},
             %{"external_id" => "2", "name" => "Pizza", "price" => 65_000}
           ] = Enum.sort_by(snapshot.products, & &1["external_id"])
  end

  test "refresh is allowed once per hour" do
    branch = branch("key-b")
    stub_catalog()

    assert {:ok, snapshot} = Catalog.refresh(branch.id, :frontpad)
    assert_received :catalog_requested

    assert {:error, {:too_early, available_at}} = Catalog.refresh(branch.id, :frontpad)
    assert available_at == DateTime.add(snapshot.checked_at, 3600)
    refute_received :catalog_requested

    snapshot
    |> Ecto.Changeset.change(checked_at: DateTime.add(DateTime.utc_now(:second), -3601))
    |> Repo.update!()

    assert {:ok, %CatalogSnapshot{}} = Catalog.refresh(branch.id, :frontpad)
    assert_received :catalog_requested
  end

  test "refresh without an api key does not call frontpad" do
    branch = branch(nil)
    stub_catalog()

    assert {:error, :missing_api_key} = Catalog.refresh(branch.id, :frontpad)
    refute_received :catalog_requested
    assert Catalog.get_snapshot(branch.id, :frontpad) == nil
  end

  test "a response from an earlier CRM route cannot replace the catalog" do
    branch = branch("old-key")

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      info = Repo.get_by!(BranchInfo, branch_id: branch.id)

      rotated = %{
        info.crm
        | generation: info.crm.generation + 1,
          frontpad: %Frontpad.Settings{api_key: "new-key"}
      }

      info |> Ecto.Changeset.change(crm: rotated) |> Repo.update!()

      Req.Test.json(conn, %{
        "result" => "success",
        "product_id" => ["1"],
        "name" => ["Soup"],
        "price" => [100]
      })
    end)

    assert {:error, :settings_changed} = Catalog.refresh(branch.id, :frontpad)
    assert Catalog.get_snapshot(branch.id, :frontpad) == nil
  end

  test "read-only staff cannot refresh through the facade" do
    branch = branch("key")
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    stub_catalog()

    assert {:error, :forbidden} = Catalog.refresh(staff, branch.id, :frontpad)
    refute_received :catalog_requested
    assert Catalog.get_snapshot(branch.id, :frontpad) == nil
  end

  test "staff cannot refresh another branch through the facade" do
    own_branch = branch("own-key")
    other_branch = branch("other-key")
    staff = insert(:staff, role: insert(:role, permissions: ["integrations.update"]))
    insert(:staff_branch, staff: staff, branch: own_branch)
    stub_catalog()

    assert {:error, :forbidden} = Catalog.refresh(staff, other_branch.id, :frontpad)
    refute_received :catalog_requested
    assert Catalog.get_snapshot(other_branch.id, :frontpad) == nil
  end
end
