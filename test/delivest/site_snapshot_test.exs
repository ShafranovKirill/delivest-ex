defmodule Delivest.SiteSnapshotTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{Relations, Repo, SiteSnapshot}
  alias Delivest.Delivery.Zone
  alias Delivest.SiteSnapshot.ImportPlan
  alias Delivest.Net.{Product, Modifier, ModifierGroup, ProductModifierGroup}
  alias Delivest.Media.File, as: MediaFile
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Printing.{Preset, Settings}
  alias Delivest.Franchise.Settings, as: FranchiseSettings
  alias Delivest.Relations.EntityRelation

  test "integration snapshot rejects fields outside its registered allowlist" do
    assert {:ok, :checked} =
             Repo.transaction(fn ->
               assert {:error, :invalid_archive} =
                        Delivest.Integrations.snapshot_put_global_integration("dadata", %{
                          "api_key" => "allowed",
                          "unexpected" => "blocked"
                        })

               assert {:error, :invalid_archive} =
                        Delivest.Integrations.snapshot_put_global_integration("unknown", %{})

               assert {:error, :invalid_archive} =
                        Delivest.Integrations.snapshot_put_global_integration("dadata", nil)

               :checked
             end)
  end

  test "snapshot preflight rejects a zone moved to another branch even with uppercase UUID" do
    target = insert(:branch)
    other = insert(:branch)

    polygon = %{
      "type" => "Polygon",
      "coordinates" => [[[37.0, 55.0], [38.0, 55.0], [38.0, 56.0], [37.0, 56.0], [37.0, 55.0]]]
    }

    zone = Repo.insert!(%Zone{name: "Moved zone", branch_id: other.id, polygon: polygon})

    plan = %{
      branches: %{},
      catalog: %{},
      entries: [%{target_id: target.id, data: %{"zones" => [%{"id" => String.upcase(zone.id)}]}}]
    }

    assert catch_throw(ImportPlan.preflight!(plan)) == {:snapshot_abort, :zone_conflict}
  end

  test "exports a branch and imports its catalog idempotently" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch, name: "Source")
    target = insert(:branch, name: "Target")
    Repo.insert!(%BranchInfo{branch_id: source.id, maintenance_enabled: true})
    franchise = Repo.one(FranchiseSettings) || Repo.insert!(%FranchiseSettings{})
    Repo.update!(FranchiseSettings.changeset(franchise, %{maintenance_enabled: true}))
    category = insert(:category, name: "Pizza")
    product = insert(:product, name: "Margherita", category_id: category.id, price: 50_000)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", source.id, "Category", category.id)

    assert {:ok, _} = Relations.create_relation(Repo, "Branch", source.id, "Product", product.id)
    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)

    Repo.delete_all(from r in EntityRelation, where: r.from_id == ^source.id)
    Repo.delete!(product)
    Repo.delete!(category)
    Repo.delete!(Repo.get_by!(BranchInfo, branch_id: source.id))
    Repo.delete!(source)
    franchise = Repo.one!(FranchiseSettings)
    Repo.update!(FranchiseSettings.changeset(franchise, %{maintenance_enabled: false}))

    assert {:ok, %{products: 1, categories: 1}} = SiteSnapshot.import(staff, target.id, archive)
    assert Repo.get_by!(BranchInfo, branch_id: target.id).maintenance_enabled
    assert Repo.one!(FranchiseSettings).maintenance_enabled
    assert Repo.get!(Product, product.id).price == 50_000
    assert Relations.related?("Branch", target.id, "Category", category.id)

    {:ok, link} =
      Relations.create_relation(Repo, "Branch", target.id, "Product", product.id, %{
        "source" => "retained"
      })

    assert {:ok, %{products: 1}} = SiteSnapshot.import(staff, target.id, archive)
    assert Repo.aggregate(Product, :count) == 1
    assert Repo.reload!(link).payload == %{"source" => "retained"}
  end

  test "local catalog restore does not change an unrelated branch version" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch)
    target = insert(:branch)
    unrelated = insert(:branch)
    category = insert(:category)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", source.id, "Category", category.id)

    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)

    source
    |> Delivest.Identity.Branch.changeset(%{
      name: "Source after #{String.slice(source.id, 0, 8)}"
    })
    |> Repo.update!()

    before_target = Repo.reload!(target).catalog_version
    before_unrelated = Repo.reload!(unrelated).catalog_version
    assert {:ok, _} = SiteSnapshot.import(staff, target.id, archive)

    assert Repo.reload!(target).catalog_version > before_target
    assert Repo.reload!(unrelated).catalog_version == before_unrelated
    assert Relations.related?("Branch", source.id, "Category", category.id)
    refute Relations.related?("Branch", target.id, "Category", category.id)
  end

  test "restore rejects a revoked actor without changing the catalog" do
    role = insert(:role, permissions: ["admin"])
    staff = insert(:staff, role: role)
    source = insert(:branch)
    target = insert(:branch)
    category = insert(:category)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", source.id, "Category", category.id)

    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)
    before_version = Repo.reload!(target).catalog_version

    role |> Ecto.Changeset.change(permissions: []) |> Repo.update!()

    assert {:error, :forbidden} = SiteSnapshot.import(staff, target.id, archive)
    assert Repo.reload!(target).catalog_version == before_version
    refute Relations.related?("Branch", target.id, "Category", category.id)
  end

  test "restoring a snapshot cannot write through a retained deleted product link" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    product = insert_branch_product(branch.id)
    assert {:ok, archive} = SiteSnapshot.export(staff, branch.id)
    deleted = DateTime.utc_now(:second)
    product |> Ecto.Changeset.change(deleted_at: deleted, name: "Archived") |> Repo.update!()
    version = Repo.reload!(branch).catalog_version

    assert {:error, :forbidden} = SiteSnapshot.import(staff, branch.id, archive)
    assert %{deleted_at: ^deleted, name: "Archived"} = Repo.reload!(product)
    assert Repo.reload!(branch).catalog_version == version
    assert Relations.related?("Branch", branch.id, "Product", product.id)
  end

  test "export excludes modifier links of deleted products but keeps shared groups" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    live = insert(:product)
    deleted = insert(:product)
    shared_group = Repo.insert!(%ModifierGroup{name: "Shared", min: 0, max: 1})
    deleted_group = Repo.insert!(%ModifierGroup{name: "Archived only", min: 0, max: 1})
    Repo.insert!(%Modifier{name: "Shared option", price: 100, group_id: shared_group.id})
    Repo.insert!(%Modifier{name: "Archived option", price: 100, group_id: deleted_group.id})
    Repo.insert!(%ProductModifierGroup{product_id: live.id, group_id: shared_group.id})
    Repo.insert!(%ProductModifierGroup{product_id: deleted.id, group_id: shared_group.id})
    Repo.insert!(%ProductModifierGroup{product_id: deleted.id, group_id: deleted_group.id})
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", live.id)
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", deleted.id)
    deleted |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second)) |> Repo.update!()

    assert {:ok, archive} = SiteSnapshot.export(staff, branch.id)
    {:ok, files} = :zip.extract(archive, [:memory])
    {_, body} = Enum.find(files, fn {name, _} -> name == ~c"data.json" end)
    data = Jason.decode!(body)

    assert Enum.map(data["products"], & &1["id"]) == [live.id]
    assert Enum.map(data["groups"], & &1["id"]) == [shared_group.id]
    assert Enum.map(data["modifiers"], & &1["group_id"]) == [shared_group.id]

    assert data["links"] == [
             %{"product_id" => live.id, "group_id" => shared_group.id, "position" => 0}
           ]
  end

  test "export rejects a product whose category is outside the branch snapshot" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    other_branch = insert(:branch)
    category = insert(:category)
    product = insert(:product, category_id: category.id)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", other_branch.id, "Category", category.id)

    assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)

    assert {:error, :invalid_archive} = SiteSnapshot.export(staff, branch.id)
    assert Repo.reload!(product).category_id == category.id
  end

  test "round-trips printing settings and rejects unknown preset fields" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch)
    target = source

    Repo.insert!(%BranchInfo{
      branch_id: source.id,
      printing: %Settings{
        kitchen_enabled: true,
        customer_enabled: true,
        kitchen: %Preset{blocks: ~w(items number), layout: Preset.layout_for(~w(items number))},
        customer: %Preset{
          blocks: ~w(qr items),
          paper: :a5,
          layout: Preset.layout_for(~w(qr items)),
          qr_url: "https://example.org/menu"
        }
      }
    })

    assert {:ok, archive} = SiteSnapshot.export_franchise(staff, [:integrations])
    source_info = Repo.get_by!(BranchInfo, branch_id: source.id)

    Repo.update!(
      BranchInfo.changeset(source_info, %{
        "printing" => %{
          "kitchen_enabled" => false,
          "kitchen" => %{"layout" => Preset.layout_for(~w(number))},
          "customer" => %{"layout" => Preset.layout_for(~w(items))}
        }
      })
    )

    assert {:ok, _} = SiteSnapshot.import_franchise(staff, archive)
    target_info = Repo.get_by!(BranchInfo, branch_id: target.id)
    assert target_info.printing.kitchen.blocks == ~w(items number)
    assert target_info.printing.kitchen.layout == Preset.layout_for(~w(items number))
    assert target_info.printing.customer.paper == :a5
    assert target_info.printing.customer.layout == Preset.layout_for(~w(qr items))

    {:ok, files} = :zip.extract(archive, [:memory])

    data =
      files
      |> Enum.find_value(fn {name, body} -> if name == ~c"data.json", do: Jason.decode!(body) end)

    data =
      update_in(data["branches"], fn branches ->
        Enum.map(branches, fn branch ->
          if branch["branch_id"] == source.id,
            do: put_in(branch, ["integrations", "printing", "customer", "unsafe"], "value"),
            else: branch
        end)
      end)

    body = Jason.encode!(data)

    files =
      Enum.map(files, fn
        {~c"data.json", _} ->
          {~c"data.json", body}

        {~c"manifest.json", raw} ->
          manifest =
            raw
            |> Jason.decode!()
            |> Map.put("data_size", byte_size(body))
            |> Map.put("data_sha256", Base.encode16(:crypto.hash(:sha256, body), case: :lower))

          {~c"manifest.json", Jason.encode!(manifest)}

        other ->
          other
      end)

    {:ok, {_, forged}} =
      :zip.create(~c"forged-printing.zip", files, [:memory, {:uncompress, :all}])

    assert {:error, :invalid_archive} = SiteSnapshot.import_franchise(staff, forged)
  end

  test "branch editor cannot import installation-global modifier entries" do
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch)
    target = insert(:branch)
    product = insert_branch_product(source.id)
    group = Repo.insert!(%ModifierGroup{name: "Shared", min: 0, max: 1})
    Repo.insert!(%ProductModifierGroup{product_id: product.id, group_id: group.id, position: 0})
    assert {:ok, archive} = SiteSnapshot.export(admin, source.id)

    permissions =
      ~w(branches.read branches.update categories.read categories.create categories.update products.read products.create products.update delivery.read delivery.update franchise.update)

    editor = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: editor, branch: target)

    assert {:error, :forbidden} = SiteSnapshot.import(editor, target.id, archive)
    assert Repo.get!(ModifierGroup, group.id).name == "Shared"
  end

  test "copies product, modifier and brand images into the destination bucket" do
    owner = self()
    initial = Application.fetch_env!(:delivest, Delivest.Media)
    on_exit(fn -> Application.put_env(:delivest, Delivest.Media, initial) end)
    store = start_supervised!({Agent, fn -> %{} end})

    Req.Test.stub(Delivest.S3Stub, fn conn ->
      path = conn.request_path

      case conn.method do
        "GET" ->
          case Agent.get(store, &Map.fetch(&1, path)) do
            {:ok, body} -> Plug.Conn.send_resp(conn, 200, body)
            :error -> Plug.Conn.send_resp(conn, 404, "missing")
          end

        "PUT" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          Agent.update(store, &Map.put(&1, path, body))
          send(owner, {:uploaded, path})
          Plug.Conn.send_resp(conn, 200, "")

        "DELETE" ->
          Agent.update(store, &Map.delete(&1, path))
          Plug.Conn.send_resp(conn, 204, "")
      end
    end)

    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch, name: "Source")
    target = insert(:branch, name: "Target")
    product = insert(:product)

    photo = Delivest.S3Stub.png(2, 2)

    media =
      Repo.insert!(%MediaFile{
        bucket: "delivest",
        key: "products/photo.png",
        original_name: "photo.png",
        mime_type: "image/png",
        size: byte_size(photo),
        context: :product,
        owner_id: product.id
      })

    product |> Ecto.Changeset.change(media_id: media.id) |> Repo.update!()
    group = Repo.insert!(%ModifierGroup{name: "Extras", min: 0, max: 1})

    modifier =
      Repo.insert!(%Modifier{
        group_id: group.id,
        name: "Cheese",
        price: 100,
        photo_key: "modifiers/photo.png"
      })

    Repo.insert!(%ProductModifierGroup{product_id: product.id, group_id: group.id})

    franchise =
      Repo.one(FranchiseSettings) || Repo.insert!(%FranchiseSettings{name: "Source brand"})

    franchise |> Ecto.Changeset.change(logo_key: "franchise/logo/main.png") |> Repo.update!()
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", source.id, "Product", product.id)

    Agent.update(store, fn files ->
      files
      |> Map.put("/delivest/products/photo.png", photo)
      |> Map.put("/delivest/modifiers/photo.png", Delivest.S3Stub.png(3, 3))
      |> Map.put("/delivest/franchise/logo/main.png", Delivest.S3Stub.png(4, 4))
    end)

    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)
    Repo.delete_all(from r in EntityRelation, where: r.from_id == ^source.id)
    Repo.delete!(%ProductModifierGroup{product_id: product.id, group_id: group.id})
    Repo.delete!(modifier)
    Repo.delete!(group)
    Repo.delete!(product)
    Repo.delete!(media)
    Repo.delete!(source)

    Application.put_env(
      :delivest,
      Delivest.Media,
      Keyword.put(initial, :public_bucket, "target-bucket")
    )

    conflicting_branch = insert(:branch, name: "Source")
    assert {:error, %Ecto.Changeset{}} = SiteSnapshot.import(staff, target.id, archive)
    assert_received {:uploaded, "/target-bucket/site-snapshot/" <> _}
    assert Repo.reload!(target).name == "Target"
    assert Repo.aggregate(Product, :count) == 0

    refute Agent.get(
             store,
             &Enum.any?(Map.keys(&1), fn key -> String.starts_with?(key, "/target-bucket/") end)
           )

    Repo.delete!(conflicting_branch)

    assert {:ok, %{products: 1, media: 1}} = SiteSnapshot.import(staff, target.id, archive)
    assert_receive {:uploaded, "/target-bucket/site-snapshot/" <> _}
    assert String.starts_with?(Repo.get!(Modifier, modifier.id).photo_key, "site-snapshot/")
    assert String.starts_with?(Repo.one!(FranchiseSettings).logo_key, "site-snapshot/")
    assert Repo.get!(MediaFile, media.id).bucket == "target-bucket"
    assert {:ok, _} = SiteSnapshot.import(staff, target.id, archive)
  end

  test "maps a catalog UUID owned by another branch into the target" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch, name: "Source")
    target = insert(:branch, name: "Target")
    category = insert(:category)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", source.id, "Category", category.id)

    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)
    source |> Delivest.Identity.Branch.changeset(%{name: "Source after export"}) |> Repo.update!()

    assert {:ok, %{created: 1, updated: 0}} = SiteSnapshot.import(staff, target.id, archive)
    assert Repo.reload!(target).name == "Source"
    assert Relations.related?("Branch", source.id, "Category", category.id)
    refute Relations.related?("Branch", target.id, "Category", category.id)

    assert [target_category] =
             Repo.all(from c in Delivest.Net.Category, where: c.id != ^category.id)

    assert Relations.related?("Branch", target.id, "Category", target_category.id)
    assert {:ok, %{created: 0, updated: 1}} = SiteSnapshot.import(staff, target.id, archive)
  end

  test "rejects a snapshot from another build before changing the branch" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    assert {:ok, archive} = SiteSnapshot.export(staff, branch.id)
    {:ok, files} = :zip.extract(archive, [:memory])

    files =
      Enum.map(files, fn
        {~c"manifest.json", body} ->
          changed = body |> Jason.decode!() |> Map.put("build", "different") |> Jason.encode!()
          {~c"manifest.json", changed}

        other ->
          other
      end)

    {:ok, {_, changed_archive}} =
      :zip.create(~c"changed.zip", files, [:memory, {:uncompress, :all}])

    assert {:error, :different_build} = SiteSnapshot.import(staff, branch.id, changed_archive)
    assert Repo.reload!(branch).name == branch.name
  end

  test "rejects a corrupt archive before any catalog change" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    assert {:error, :invalid_archive} = SiteSnapshot.import(staff, branch.id, "broken")
    assert Repo.aggregate(Product, :count) == 0
  end

  test "rejects invalid product price before importing records" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch)
    target = insert(:branch, name: "Target")
    product = insert(:product, price: 1000)
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", source.id, "Product", product.id)
    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)
    {:ok, files} = :zip.extract(archive, [:memory])

    data =
      files
      |> Enum.find_value(fn {path, body} -> if path == ~c"data.json", do: Jason.decode!(body) end)

    data = %{data | "products" => [Map.put(hd(data["products"]), "price", -1)]}
    body = Jason.encode!(data)

    files =
      Enum.map(files, fn
        {~c"data.json", _} ->
          {~c"data.json", body}

        {~c"manifest.json", manifest} ->
          value =
            manifest
            |> Jason.decode!()
            |> Map.put("data_size", byte_size(body))
            |> Map.put("data_sha256", :crypto.hash(:sha256, body) |> Base.encode16(case: :lower))

          {~c"manifest.json", Jason.encode!(value)}

        other ->
          other
      end)

    {:ok, {_, invalid}} = :zip.create(~c"invalid.zip", files, [:memory, {:uncompress, :all}])
    assert {:error, :invalid_archive} = SiteSnapshot.import(staff, target.id, invalid)
    assert Repo.reload!(target).name == "Target"
  end

  test "rejects forged nested settings before applying the branch" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch, name: "Source")
    target = insert(:branch, name: "Target")
    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)
    {:ok, files} = :zip.extract(archive, [:memory])

    data =
      files
      |> Enum.find_value(fn
        {~c"data.json", body} -> Jason.decode!(body)
        _ -> nil
      end)
      |> Map.put("info", %{"fulfillment" => %{"secret" => "forged"}})
      |> Jason.encode!()

    files =
      Enum.map(files, fn
        {~c"data.json", _} ->
          {~c"data.json", data}

        {~c"manifest.json", body} ->
          manifest =
            body
            |> Jason.decode!()
            |> Map.put("data_size", byte_size(data))
            |> Map.put("data_sha256", :crypto.hash(:sha256, data) |> Base.encode16(case: :lower))

          {~c"manifest.json", Jason.encode!(manifest)}

        other ->
          other
      end)

    {:ok, {_, forged_archive}} =
      :zip.create(~c"forged.zip", files, [:memory, {:uncompress, :all}])

    assert {:error, :invalid_archive} = SiteSnapshot.import(staff, target.id, forged_archive)
    assert Repo.reload!(target).name == "Target"
  end

  test "rejects a Unix symlink even when OTP lists the entry as a regular file" do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    assert {:ok, archive} = SiteSnapshot.export(staff, branch.id)
    end_offset = byte_size(archive) - 22

    <<0x06054B50::little-32, _::binary-size(12), directory_offset::little-32, 0::16>> =
      binary_part(archive, end_offset, 22)

    attributes_offset = directory_offset + 38
    <<prefix::binary-size(attributes_offset), _attributes::32, suffix::binary>> = archive
    archive = <<prefix::binary, 0xA1FF0000::little-32, suffix::binary>>

    assert {:error, :invalid_archive} = SiteSnapshot.import(staff, branch.id, archive)
  end
end
