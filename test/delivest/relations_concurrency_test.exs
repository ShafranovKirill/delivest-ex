defmodule Delivest.RelationsConcurrencyTest do
  use ExUnit.Case, async: false

  import Delivest.Factory
  alias Delivest.{Relations, Repo}
  alias Delivest.Relations.EntityRelation
  alias Ecto.Adapters.SQL.Sandbox
  import Ecto.Changeset, only: [change: 2]

  test "a competing writer wins the unique key and attach returns its committed row" do
    race_attach(:direct)
  end

  test "two attach commands serialize and the second queues no additional revisions" do
    race_attach(:facade)
  end

  test "owner added while editor waits on the target invalidates the command" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {a, b, product, staff}} =
        Repo.transaction(fn ->
          a = insert(:branch)
          b = insert(:branch)
          product = insert(:product)
          staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
          assert {:ok, _} = Relations.create_relation(Repo, "Branch", a.id, "Product", product.id)
          {a, b, product, staff}
        end)

      parent = self()

      {:ok, contender} =
        Repo.transaction(fn ->
          Repo.query!("SELECT id FROM products WHERE id = $1 FOR UPDATE", [
            Ecto.UUID.dump!(product.id)
          ])

          contender =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                Repo.transaction(fn ->
                  [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                  send(parent, {:contender, pid})

                  Delivest.Relations.command(
                    Delivest.Relations.Context.editor(Repo, staff, a.id),
                    %{
                      key: :branch_products,
                      from: a.id,
                      to: product.id,
                      action: {:attach, {:replace, %{"changed" => true}}}
                    }
                  )
                end)
              end)
            end)

          assert_receive {:contender, pid}, 5_000
          await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)
          assert {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Product", product.id)
          contender
        end)

      assert {:error, _} = Task.await(contender, 10_000)
      assert Repo.get_by!(EntityRelation, from_id: a.id, to_id: product.id).payload == %{}

      Repo.transaction(fn ->
        Repo.delete!(product)
        Repo.delete!(a)
        Repo.delete!(b)
        Repo.delete!(staff)
        Repo.delete!(Repo.get!(Delivest.Identity.Role, staff.role_id))
      end)
    end)
  end

  for lifecycle <- [:archive, :delete], first <- [:attach, :lifecycle] do
    test "#{first} before #{lifecycle} waits and preserves the lifecycle outcome" do
      race_lifecycle(unquote(lifecycle), unquote(first))
    end
  end

  defp race_lifecycle(lifecycle, first) do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {branch, product}} = Repo.transaction(fn -> {insert(:branch), insert(:product)} end)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            if stored = Repo.get(Delivest.Net.Product, product.id), do: Repo.delete!(stored)
            if stored = Repo.get(Delivest.Identity.Branch, branch.id), do: Repo.delete!(stored)
          end)
        end)
      end)

      parent = self()

      {:ok, contender} =
        Repo.transaction(fn ->
          first_result = lifecycle_action(first, lifecycle, branch, product)
          assert match?({:ok, _}, first_result)

          contender =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                Repo.transaction(fn ->
                  [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                  send(parent, {:contender, pid})
                  lifecycle_action(other(first), lifecycle, branch, product)
                end)
              end)
            end)

          assert_receive {:contender, pid}, 5_000
          await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)
          contender
        end)

      second_result = Task.await(contender, 10_000)

      case {lifecycle, first} do
        {:archive, :attach} ->
          assert {:ok, {:ok, _}} = second_result
          assert Relations.related?("Branch", branch.id, "Product", product.id)

        {:archive, :lifecycle} ->
          assert {:error, _} = second_result
          refute Relations.related?("Branch", branch.id, "Product", product.id)

        {:delete, :attach} ->
          assert {:ok, {:ok, _}} = second_result
          refute Relations.related?("Branch", branch.id, "Product", product.id)

        {:delete, :lifecycle} ->
          assert {:error, _} = second_result
          refute Relations.related?("Branch", branch.id, "Product", product.id)
      end
    end)
  end

  defp lifecycle_action(:attach, _, branch, product),
    do: Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)

  defp lifecycle_action(:lifecycle, :archive, _, product),
    do: Repo.update(change(product, deleted_at: DateTime.utc_now(:second)))

  defp lifecycle_action(:lifecycle, :delete, _, product), do: Repo.delete(product)

  defp other(:attach), do: :lifecycle
  defp other(:lifecycle), do: :attach

  defp race_attach(writer) do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {branch, product}} = Repo.transaction(fn -> {insert(:branch), insert(:product)} end)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            Relations.delete_relation(Repo, "Branch", branch.id, "Product", product.id)
            Repo.delete!(product)
            Repo.delete!(branch)
          end)
        end)
      end)

      parent = self()

      {:ok, {winner, contender}} =
        Repo.transaction(fn ->
          winner = write_first(writer, branch, product)

          contender =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                Repo.transaction(fn ->
                  [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                  send(parent, {:contender, pid})

                  {:ok, actual} =
                    Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)

                  pending =
                    Repo.query!("""
                    SELECT section, scope, delta FROM storefront_revision_pending
                    WHERE transaction_id = pg_current_xact_id() AND section IN ('menu', 'stories')
                    """)

                  {actual, pending.rows}
                end)
              end)
            end)

          assert_receive {:contender, pid}, 5_000
          await_blocked(pid, System.monotonic_time(:millisecond) + 5_000)
          {winner, contender}
        end)

      assert {:ok, {actual, []}} = Task.await(contender, 10_000)
      assert actual == Repo.get!(EntityRelation, winner.id)
      assert actual.payload == %{"source" => "import"}
      assert Relations.list_source_ids("Product", product.id, "Branch") == [branch.id]
    end)
  end

  defp write_first(:facade, branch, product) do
    {:ok, row} =
      Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id, %{
        "source" => "import"
      })

    row
  end

  # A writer bypassing the facade can race the initial locked lookup.
  defp write_first(:direct, branch, product) do
    Repo.insert!(%EntityRelation{
      from_entity_type: "Branch",
      from_id: branch.id,
      to_entity_type: "Product",
      to_id: product.id,
      payload: %{"source" => "import"}
    })
  end

  defp await_blocked(pid, deadline) do
    [[blocked]] = Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows

    unless blocked do
      assert System.monotonic_time(:millisecond) < deadline,
             "second writer never waited for the first"

      Process.sleep(10)
      await_blocked(pid, deadline)
    end
  end
end
