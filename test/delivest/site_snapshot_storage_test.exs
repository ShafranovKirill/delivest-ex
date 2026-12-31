defmodule Delivest.SiteSnapshotStorageTest.Memory do
  @behaviour Delivest.SiteSnapshot.Storage

  def get(bucket, key) do
    Agent.get(store(), fn objects ->
      case Map.fetch(objects, {bucket, key}) do
        {:ok, body} -> {:ok, body}
        :error -> {:error, {:http_error, 404, nil}}
      end
    end)
  end

  def put(bucket, key, body, _type) do
    Agent.update(ops(), &(&1 + 1))
    Agent.update(store(), &Map.put(&1, {bucket, key}, body))
    :ok
  end

  def delete(bucket, key) do
    Agent.update(ops(), &(&1 + 1))
    Agent.update(store(), &Map.delete(&1, {bucket, key}))
    :ok
  end

  def exists?(bucket, key), do: Agent.get(store(), &Map.has_key?(&1, {bucket, key}))

  defp store, do: Application.fetch_env!(:delivest, :site_snapshot_storage_agent)
  defp ops, do: Application.fetch_env!(:delivest, :site_snapshot_storage_ops)
end

defmodule Delivest.SiteSnapshotStorageTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{Relations, Repo, SiteSnapshot}
  alias Delivest.Media.File, as: MediaFile
  alias Delivest.Net.Product
  alias Delivest.Relations.EntityRelation

  test "foreign media stays attached to its branch and link audit counts only" do
    old_media_config = Application.fetch_env!(:delivest, Delivest.Media)
    store = start_supervised!({Agent, fn -> %{} end})
    {:ok, ops} = Agent.start_link(fn -> 0 end)

    Application.put_env(:delivest, :site_snapshot_storage, __MODULE__.Memory)
    Application.put_env(:delivest, :site_snapshot_storage_agent, store)
    Application.put_env(:delivest, :site_snapshot_storage_ops, ops)

    Application.put_env(
      :delivest,
      Delivest.Media,
      Keyword.merge(old_media_config, public_bucket: "snapshot-test", public_host: "storage.test")
    )

    on_exit(fn ->
      Application.delete_env(:delivest, :site_snapshot_storage)
      Application.delete_env(:delivest, :site_snapshot_storage_agent)
      Application.delete_env(:delivest, :site_snapshot_storage_ops)
      Application.put_env(:delivest, Delivest.Media, old_media_config)
    end)

    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    source = insert(:branch, name: "Snapshot source")
    target = insert(:branch, name: "Snapshot target")
    foreign = insert(:branch, name: "Other branch")

    product =
      insert(:product, description: "https://storage.test/snapshot-test/missing-direct.png")

    image = Delivest.S3Stub.png(2, 2)

    file =
      Repo.insert!(%MediaFile{
        bucket: "snapshot-test",
        key: "saved.png",
        original_name: "saved.png",
        mime_type: "image/png",
        size: byte_size(image),
        context: :product,
        owner_id: staff.id
      })

    Agent.update(store, &Map.put(&1, {"snapshot-test", "saved.png"}, image))
    product |> Ecto.Changeset.change(media_id: file.id) |> Repo.update!()
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", source.id, "Product", product.id)
    assert {:ok, archive} = SiteSnapshot.export(staff, source.id)

    editor =
      insert(:staff,
        role:
          insert(:role,
            permissions:
              ~w(branches.read categories.read products.read delivery.read franchise.update)
          )
      )

    insert(:staff_branch, staff: editor, branch: target)
    assert {:error, :forbidden} = SiteSnapshot.export(editor, source.id)

    Repo.delete_all(from r in EntityRelation, where: r.from_id == ^source.id)
    Repo.delete!(product)
    Repo.delete!(source)

    foreign_product = insert(:product, media_id: file.id)

    assert {:ok, _} =
             Relations.create_relation(Repo, "Branch", foreign.id, "Product", foreign_product.id)

    Repo.insert!(%MediaFile{
      bucket: "snapshot-test",
      key: "missing.png",
      original_name: "missing.png",
      mime_type: "image/png",
      size: byte_size(image),
      context: :product,
      owner_id: staff.id
    })

    before = SiteSnapshot.audit_storage_links()
    zero = %{direct: 0, unavailable: 0}

    assert before == %{
             media_file: %{direct: 0, unavailable: 1},
             product: zero,
             stock: zero,
             modifier: zero,
             tag: zero,
             franchise: zero,
             branch_info: zero,
             legal_document: zero
           }

    id = make_ref()
    parent = self()

    :telemetry.attach(
      id,
      [:delivest, :repo, :query],
      fn _, _, metadata, _ ->
        if Regex.match?(~r/^\s*(INSERT|UPDATE|DELETE)\b/i, metadata.query),
          do: send(parent, :snapshot_write)
      end,
      nil
    )

    target = target |> Ecto.Changeset.change(name: "Probe target") |> Repo.update!()
    assert_receive :snapshot_write
    target |> Ecto.Changeset.change(name: "Snapshot target") |> Repo.update!()
    assert_receive :snapshot_write

    before_ops = Agent.get(ops, & &1)
    assert {:error, :invalid_archive} = SiteSnapshot.import(staff, target.id, "damaged")
    :telemetry.detach(id)
    refute_receive :snapshot_write
    assert Agent.get(ops, & &1) == before_ops
    assert SiteSnapshot.audit_storage_links() == before
    assert Repo.reload!(target).name == "Snapshot target"
    assert {:error, :forbidden} = SiteSnapshot.import(editor, foreign.id, archive)

    assert {:ok, _} = SiteSnapshot.import(staff, target.id, archive)
    assert Repo.reload!(foreign_product).media_id == file.id
    assert Repo.reload!(file).key == "saved.png"

    restored = Repo.get!(Product, product.id)
    refute restored.media_id == file.id
    assert Repo.get!(MediaFile, restored.media_id).owner_id == staff.id

    assert SiteSnapshot.audit_storage_links() == %{
             media_file: %{direct: 0, unavailable: 1},
             product: %{direct: 1, unavailable: 1},
             stock: zero,
             modifier: zero,
             tag: zero,
             franchise: zero,
             branch_info: zero,
             legal_document: zero
           }
  end
end
