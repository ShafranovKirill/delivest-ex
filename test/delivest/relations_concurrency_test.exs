defmodule Delivest.RelationsConcurrencyTest do
  use ExUnit.Case, async: false

  import Delivest.Factory
  alias Delivest.{Relations, Repo}
  alias Delivest.Relations.EntityRelation
  alias Ecto.Adapters.SQL.Sandbox

  test "a competing writer wins the unique key and attach returns its committed row" do
    race_attach(:direct)
  end

  test "two attach commands serialize and the second queues no additional revisions" do
    race_attach(:facade)
  end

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
