defmodule Delivest.Storefront.RevisionsTest do
  use ExUnit.Case, async: false

  alias Delivest.Repo
  alias Delivest.Storefront.Revisions
  alias Delivest.{Relations, Net.Catalogs}
  alias Delivest.Relations.Context

  test "nested catalog command publishes after outer commit and stays silent on rollback" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      {:ok, {branch, product, role, staff}} =
        Repo.transaction(fn ->
          role = Delivest.Factory.insert(:role, permissions: ["admin"])

          {Delivest.Factory.insert(:branch), Delivest.Factory.insert(:product), role,
           Delivest.Factory.insert(:staff, role: role)}
        end)

      Phoenix.PubSub.subscribe(Delivest.PubSub, "branch_products:#{branch.id}")
      context = Context.editor(Repo, staff, branch.id)

      intent = %{
        key: :branch_products,
        from: branch.id,
        to: product.id,
        action: {:attach, :preserve}
      }

      assert {:error, :cancel} =
               Repo.transaction(fn ->
                 assert {:ok, _} =
                          Catalogs.write_scoped(
                            fn -> [branch.id] end,
                            fn -> Relations.command(context, intent) end
                          )

                 refute_receive :catalog_changed
                 Repo.rollback(:cancel)
               end)

      refute Relations.related?("Branch", branch.id, "Product", product.id)
      refute_receive :catalog_changed

      assert {:ok, _} =
               Repo.transaction(fn ->
                 assert {:ok, _} =
                          Catalogs.write_scoped(
                            fn -> [branch.id] end,
                            fn -> Relations.command(context, intent) end
                          )
               end)

      assert_receive :catalog_changed, 1_000
      assert Relations.related?("Branch", branch.id, "Product", product.id)

      Repo.transaction(fn ->
        Repo.delete!(product)
        Repo.delete!(branch)
        Repo.delete!(staff)
        Repo.delete!(role)
      end)
    end)
  end

  test "shared product revisions reach only its owner branches" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      Repo.transaction(fn ->
        a = Delivest.Factory.insert(:branch)
        b = Delivest.Factory.insert(:branch)
        c = Delivest.Factory.insert(:branch)
        product = Delivest.Factory.insert_branch_product(a.id)

        {:ok, _} =
          Delivest.Relations.create_relation(Repo, "Branch", b.id, "Product", product.id)

        [a_before, b_before, c_before] = Enum.map([a, b, c], &revision(&1.id))
        global_before = revision("*")
        product |> Ecto.Changeset.change(name: "Shared revision") |> Repo.update!()

        assert Enum.map([a, b, c], &revision(&1.id)) ==
                 [a_before + 1, b_before + 1, c_before]

        assert revision("*") == global_before

        [a_after, b_after, c_after] = Enum.map([a, b, c], &revision(&1.id))

        Repo.insert!(%Delivest.Net.ProductStop{
          product_id: product.id,
          branch_id: a.id,
          source: "manual"
        })

        assert Enum.map([a, b, c], &revision(&1.id)) ==
                 [a_after + 1, b_after, c_after]

        assert revision("*") == global_before

        {1, _} =
          Delivest.Relations.delete_relation("Branch", b.id, "Product", product.id)

        assert revision(b.id) == b_after + 1
        assert revision(c.id) == c_after
        Repo.rollback(:tested)
      end)
    end)
  end

  test "independent transactions and compaction preserve the effective revision" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      scope = Ecto.UUID.generate()
      options = Keyword.take(Repo.config(), [:hostname, :port, :username, :password, :database])
      {:ok, first} = Postgrex.start_link(options)
      {:ok, second} = Postgrex.start_link(options)

      try do
        Postgrex.query!(first, "SET statement_timeout = '2s'", [])
        Postgrex.query!(second, "SET statement_timeout = '2s'", [])
        Postgrex.query!(first, "BEGIN", [])
        Postgrex.query!(second, "BEGIN", [])
        Postgrex.query!(first, "SELECT storefront_record_revision('menu', $1)", [scope])
        Postgrex.query!(second, "SELECT storefront_record_revision('menu', $1)", [scope])

        assert revision(scope) == 0
        Postgrex.query!(second, "COMMIT", [])
        assert revision(scope) == 1
        Postgrex.query!(first, "COMMIT", [])
        assert revision(scope) == 2

        assert pending(scope) == 2
        assert {:ok, 1} = Revisions.compact(1)
        assert revision(scope) == 2
        assert {:ok, compacted} = Revisions.compact(10_000)
        assert compacted >= 1
        assert pending(scope) == 0
        assert revision(scope) == 2
      after
        Postgrex.query(first, "ROLLBACK", [])
        Postgrex.query(second, "ROLLBACK", [])

        Postgrex.query!(
          first,
          "DELETE FROM storefront_revision_pending WHERE section = 'menu' AND scope = $1",
          [scope]
        )

        Postgrex.query!(
          first,
          "DELETE FROM storefront_revisions WHERE section = 'menu' AND scope = $1",
          [scope]
        )

        GenServer.stop(first)
        GenServer.stop(second)
      end
    end)
  end

  defp revision(scope) do
    [[value]] =
      Repo.query!(
        """
        SELECT COALESCE(SUM(revision), 0)::bigint FROM (
          SELECT revision FROM storefront_revisions WHERE section = 'menu' AND scope = $1
          UNION ALL
          SELECT delta FROM storefront_revision_pending WHERE section = 'menu' AND scope = $1
        ) changes
        """,
        [scope]
      ).rows

    value
  end

  defp pending(scope) do
    [[count]] =
      Repo.query!(
        "SELECT COUNT(*) FROM storefront_revision_pending WHERE section = 'menu' AND scope = $1",
        [scope]
      ).rows

    count
  end
end
