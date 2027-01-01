if System.get_env("RELIX_BASELINE_PATH") do
  defmodule Delivest.RelationsBaselineBenchmarkTest do
    use Delivest.DataCase, async: false

    import Delivest.Factory
    alias Delivest.Relations
    alias Delivest.Net.{BranchScope, Product, SharedOwnership}
    @moduletag timeout: 600_000
    @repeats 100
    @warmups 10

    test "records the legacy ownership read baseline" do
      branch = insert(:branch)
      product = insert(:product)
      rows = Enum.map(1..101, fn _ -> insert(:branch) end)

      Enum.each(rows, fn owner ->
        assert {:ok, _} =
                 Relations.create_relation(Repo, "Branch", owner.id, "Product", product.id)
      end)

      shared =
        measure("shared_101_reverse", 101, fn ->
          Relations.list_source_ids(Repo, "Product", product.id, "Branch")
        end)

      assert length(shared.result) == 101

      {_products, samples} =
        Enum.reduce([1, 100, 1_000], {[], []}, fn size, {products, samples} ->
          missing = size - length(products)

          additional =
            Enum.map(1..missing, fn _ ->
              item = insert(:product)

              assert {:ok, _} =
                       Relations.create_relation(Repo, "Branch", branch.id, "Product", item.id)

              item
            end)

          products = products ++ additional

          direct =
            measure("direct", size, fn ->
              Relations.list_target_ids(Repo, "Branch", branch.id, "Product")
            end)

          assert length(direct.result) == size

          aggregate =
            measure("owners_aggregate", size, fn ->
              SharedOwnership.branches_by_id("Product", Enum.map(products, & &1.id))
            end)

          assert map_size(aggregate.result) == size

          batch =
            measure("batch_targets", size, fn ->
              Repo.all(Relations.branch_targets_query("Product", [branch.id]))
            end)

          assert length(batch.result) == size

          card =
            case System.get_env("RELIX_CARD_SQL") do
              value when value in ["1", "2"] ->
                id = List.last(products).id

                reading =
                  measure(
                    "product_card",
                    size,
                    fn ->
                      case BranchScope.fetch(Product, branch.id, id) do
                        {:ok, product} -> [product.id]
                        other -> other
                      end
                    end,
                    String.to_integer(value)
                  )

                assert reading.result == [id]
                [reading]

              _ ->
                []
            end

          {products, samples ++ [direct, aggregate, batch] ++ card}
        end)

      empty =
        measure("empty_reverse", 0, fn ->
          Relations.list_source_ids(Repo, "Product", Ecto.UUID.generate(), "Branch")
        end)

      assert empty.result == []

      empty_input =
        measure(
          "empty_input",
          0,
          fn ->
            SharedOwnership.branches_by_id("Product", [])
          end,
          0
        )

      assert empty_input.result == %{}

      readings = [shared | samples] ++ [empty, empty_input]

      plans =
        readings
        |> Enum.flat_map(fn reading ->
          reading.plans
          |> Enum.with_index(1)
          |> Enum.map(fn {plan, index} ->
            %{
              name: reading.sample.name,
              size: reading.sample.size,
              query_index: index,
              plan: plan
            }
          end)
        end)

      report = %{
        fixture: %{
          products: 1_001,
          owners_of_shared_product: 101,
          warmups: @warmups,
          repeats: @repeats,
          transaction: "Ecto SQL sandbox transaction"
        },
        environment: %{
          server_sha: System.get_env("RELIX_SERVER_SHA"),
          otp: System.otp_release(),
          elixir: System.version()
        },
        samples: Enum.map(readings, & &1.sample),
        plans: plans,
        gaps: [
          "menu and import end-to-end plans",
          "lock wait distribution on independent connections",
          "row and buffer counts for complete workflows",
          "process memory is a net heap delta after each operation; it can be negative after GC"
        ]
      }

      path = System.fetch_env!("RELIX_BASELINE_PATH")
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, Jason.encode!(report, pretty: true))
    end

    defp measure(name, size, operation, expected_queries \\ 1) do
      Enum.each(1..@warmups, fn _ -> operation.() end)
      id = {__MODULE__, make_ref()}
      parent = self()

      :telemetry.attach(
        id,
        [:delivest, :repo, :query],
        fn _, _, metadata, _ ->
          if self() == parent and select_query?(metadata.query),
            do: send(parent, {:baseline_sql, id, metadata.query, metadata.params})
        end,
        nil
      )

      try do
        runs =
          Enum.map(1..@repeats, fn _ ->
            before_memory = :erlang.process_info(self(), :memory) |> elem(1)
            started = System.monotonic_time()
            result = operation.()

            micros =
              System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond)

            after_memory = :erlang.process_info(self(), :memory) |> elem(1)
            {result, micros, after_memory - before_memory, drain_sql(id, [])}
          end)

        {result, _, _, _} = hd(runs)

        assert Enum.all?(runs, &(length(elem(&1, 3)) == expected_queries)),
               "expected #{expected_queries} SQL queries per #{name} read"

        times = runs |> Enum.map(&elem(&1, 1)) |> Enum.sort()
        memory = runs |> Enum.map(&elem(&1, 2)) |> Enum.sort()

        %{
          result: result,
          plans: runs |> hd() |> elem(3) |> Enum.map(&explain_select/1),
          sample: %{
            name: name,
            size: size,
            returned_rows: if(is_map(result), do: map_size(result), else: length(result)),
            p50_us: percentile(times, 0.50),
            p95_us: percentile(times, 0.95),
            process_memory_delta_p50_bytes: percentile(memory, 0.50),
            process_memory_delta_p95_bytes: percentile(memory, 0.95),
            sql_counts: Enum.map(runs, &length(elem(&1, 3)))
          }
        }
      after
        :telemetry.detach(id)
      end
    end

    defp drain_sql(id, events) do
      receive do
        {:baseline_sql, ^id, query, params} -> drain_sql(id, [{query, params} | events])
      after
        0 -> Enum.reverse(events)
      end
    end

    defp percentile(sorted, fraction) do
      Enum.at(sorted, max(ceil(length(sorted) * fraction) - 1, 0))
    end

    defp explain_select(nil), do: nil

    defp explain_select({query, params}) do
      Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> query, params).rows
      |> hd()
      |> hd()
    end

    defp select_query?(query) when is_binary(query),
      do: String.starts_with?(String.upcase(String.trim_leading(query)), "SELECT")

    defp select_query?(_), do: false
  end
end
