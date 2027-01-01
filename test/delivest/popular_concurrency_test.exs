defmodule Delivest.PopularConcurrencyTest do
  use ExUnit.Case, async: false

  import Delivest.Factory
  import Ecto.Query

  alias Delivest.{Popular, Relations, Repo, Storefront}
  alias Delivest.Storefront.Revisions
  alias Ecto.Adapters.SQL.Sandbox

  for command <- [:add, :replace], first <- [:ownership, :popular] do
    test "#{command} and ownership transfer serialize with #{first} first" do
      ownership_race(unquote(command), unquote(first))
    end
  end

  defp ownership_race(command, first) do
    with_branch(fn branch, other, admin, [product | _] ->
      pick = fn -> pick_product(command, admin, branch.id, product) end

      move = fn ->
        Repo.transaction(fn ->
          assert {1, nil} =
                   Relations.delete_relation(Repo, "Branch", branch.id, "Product", product)

          assert {:ok, _} = Relations.attach(Repo, other.id, :product, product)
        end)
      end

      case first do
        :ownership ->
          reason = if command == :add, do: :product_not_found, else: :invalid_products
          assert {:error, ^reason} = serialize(move, pick)
          assert Popular.list_product_ids(branch.id) == []

        :popular ->
          assert {:ok, _} = serialize(pick, move)
      end

      assert Relations.list_source_ids("Product", product, "Branch") == [other.id]
      assert Popular.list_products(branch.id) == []
    end)
  end

  for command <- [:add, :replace] do
    test "#{command} rechecks permissions after waiting for the product" do
      with_branch(fn branch, _, admin, [product | _] ->
        version = Repo.reload!(branch).catalog_version

        revoke = fn ->
          Repo.query!("SELECT id FROM products WHERE id = $1 FOR UPDATE", [
            Ecto.UUID.dump!(product)
          ])

          admin.role |> Ecto.Changeset.change(permissions: []) |> Repo.update()
        end

        pick = fn ->
          pick_product(unquote(command), admin, branch.id, product)
        end

        assert {:error, :forbidden} = serialize(revoke, pick)
        assert Popular.list_product_ids(branch.id) == []
        assert Repo.reload!(branch).catalog_version == version
      end)
    end
  end

  defp pick_product(:add, admin, branch_id, product),
    do: Popular.add_product(admin, branch_id, product)

  defp pick_product(:replace, admin, branch_id, product),
    do: Popular.replace_products(admin, branch_id, [product])

  test "reorder rolls back when permissions are revoked while waiting for the branch" do
    with_branch(fn branch, _, admin, [a, b, _] ->
      {:ok, _} = Popular.replace_products(admin, branch.id, [a, b])
      entries = Popular.list_entries(branch.id)
      version = Repo.reload!(branch).catalog_version

      revoke = fn ->
        Repo.query!("SELECT id FROM branches WHERE id = $1 FOR UPDATE", [
          Ecto.UUID.dump!(branch.id)
        ])

        admin.role |> Ecto.Changeset.change(permissions: []) |> Repo.update()
      end

      reorder = fn -> Popular.reorder(admin, branch.id, [b, a], [a, b]) end
      assert {:error, :forbidden} = serialize(revoke, reorder)
      assert Popular.list_entries(branch.id) == entries
      assert Repo.reload!(branch).catalog_version == version
    end)
  end

  test "an editor waiting on a different order of the same products cannot overwrite it" do
    with_branch(fn branch, _, admin, [a, b, c] ->
      editor = insert(:staff, role: admin.role)

      try do
        {:ok, _} = Popular.replace_products(admin, branch.id, [a, b, c])
        first = fn -> Popular.reorder(admin, branch.id, [b, a, c], [a, b, c]) end
        second = fn -> Popular.reorder(editor, branch.id, [c, b, a], [a, b, c]) end
        assert {:error, :invalid_order} = serialize(first, second)
        assert Popular.list_product_ids(branch.id) == [b, a, c]
      after
        delete_staff(editor)
      end
    end)
  end

  test "a replacement invalidates a waiting reorder with the old membership" do
    with_branch(fn branch, _, admin, [a, b, c] ->
      {:ok, _} = Popular.replace_products(admin, branch.id, [a, b])
      replace = fn -> Popular.replace_products(admin, branch.id, [b, c]) end
      reorder = fn -> Popular.reorder(admin, branch.id, [b, a]) end
      assert {:error, :invalid_order} = serialize(replace, reorder)
      assert Popular.list_product_ids(branch.id) == [b, c]
    end)
  end

  test "only a committed change evicts the old menu and advances the menu and stories manifest" do
    with_branch(fn branch, _, admin, [a, b, _] ->
      {:ok, _} = Popular.replace_products(admin, branch.id, [a, b])
      Cachex.clear(:storefront_cache)
      before = versions(branch)
      key = {:branch_catalog, branch.id, before.catalog}
      {:ok, _} = Cachex.put(:menu_cache, key, :previous)
      on_exit(fn -> Cachex.del(:menu_cache, key) end)
      :ok = Phoenix.PubSub.subscribe(Delivest.PubSub, "branch_products:#{branch.id}")

      write = fn ->
        assert {:ok, _} = Popular.reorder(admin, branch.id, [b, a])
        assert Popular.list_product_ids(branch.id) == [b, a]
        assert {:ok, _menu} = Delivest.Storefront.get_menu_for_branch(branch.id)
        next_key = {:branch_catalog, branch.id, before.catalog + 1}
        assert {:ok, nil} = Cachex.get(:menu_cache, next_key)
        assert {:ok, :previous} = Cachex.get(:menu_cache, key)
        refute_received :catalog_changed
      end

      assert {:error, :cancel} =
               Repo.transaction(fn ->
                 write.()
                 Repo.rollback(:cancel)
               end)

      assert Popular.list_product_ids(branch.id) == [a, b]
      assert versions(branch) == before
      assert {:ok, :previous} = Cachex.get(:menu_cache, key)
      refute_received :catalog_changed

      assert {:ok, _} = Popular.reorder(admin, branch.id, [a, b])
      assert {:ok, _} = Popular.replace_products(admin, branch.id, [a, b])
      assert versions(branch) == before
      assert {:ok, :previous} = Cachex.get(:menu_cache, key)
      refute_received :catalog_changed

      assert {:ok, _} = Repo.transaction(write)
      assert_receive :catalog_changed, 1_000
      refute_received :catalog_changed
      assert {:ok, nil} = Cachex.get(:menu_cache, key)
      current = versions(branch)
      assert current.catalog == before.catalog + 1
      refute current.menu == before.menu
      refute current.stories == before.stories
      assert String.ends_with?(current.stories, "|" <> current.menu)
    end)
  end

  test "replacement audit publication follows the outer transaction" do
    with_branch(fn branch, _, admin, [id | _] ->
      :ok = Delivest.Audit.subscribe()

      write = fn ->
        assert {:ok, _} = Popular.replace_products(admin, branch.id, [id])
        refute_received {:audit_event, %{action: "popular.products_replaced"}}
      end

      assert {:error, :cancel} =
               Repo.transaction(fn ->
                 write.()
                 Repo.rollback(:cancel)
               end)

      refute_received {:audit_event, %{action: "popular.products_replaced"}}
      assert {:ok, _} = Repo.transaction(write)
      assert_receive {:audit_event, %{action: "popular.products_replaced"}}, 1_000
    end)
  end

  defp versions(branch) do
    :ok = Revisions.sync()
    assert {:ok, %{revisions: versions}} = Storefront.manifest(branch.id)

    %{
      catalog: Repo.reload!(branch).catalog_version,
      menu: versions.menu,
      stories: versions.stories
    }
  end

  defp with_branch(run) do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {branch, other, admin, products}} =
        Repo.transaction(fn ->
          branch = insert(:branch, is_active: true)
          other = insert(:branch, is_active: true)
          admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
          products = for _ <- 1..3, do: insert_branch_product(branch.id)
          {:ok, _} = Popular.update_settings(admin, branch.id, %{mode: :manual})
          {branch, other, Repo.preload(admin, :role), products}
        end)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          {:ok, _} =
            Repo.transaction(fn ->
              Enum.each(products, &Repo.delete!/1)
              delete_staff(admin)
              Repo.delete!(admin.role)
              Repo.delete!(branch)
              Repo.delete!(other)
            end)

          Revisions.sync()
        end)
      end)

      run.(branch, other, admin, Enum.map(products, & &1.id))
    end)
  end

  defp delete_staff(staff) do
    Repo.delete_all(from e in Delivest.Audit.Event, where: e.actor_id == ^staff.id)
    Repo.delete!(staff)
  end

  defp serialize(first, second) do
    parent = self()

    {:ok, contender} =
      Repo.transaction(fn ->
        assert {:ok, _} = first.()

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
              send(parent, {:contender, pid})
              second.()
            end)
          end)

        assert_receive {:contender, pid}, 5_000
        await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)
        task
      end)

    Task.await(contender, 10_000)
  end

  defp await_blocked(pid, deadline) do
    [[blocked]] = Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows

    unless blocked do
      assert System.monotonic_time(:millisecond) < deadline,
             "second writer never waited for the first"

      await_blocked(pid, deadline)
    end
  end
end
