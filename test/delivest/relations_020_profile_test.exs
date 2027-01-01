if System.get_env("RELIX_020_PROFILE_PATH") do
  defmodule Delivest.Relations020ProfileTest do
    use Delivest.DataCase, async: false

    import Ecto.Query
    import Delivest.Factory

    alias Delivest.{Relations, Repo}
    alias Delivest.Net.{BranchScope, Product, SharedOwnership}

    @moduletag timeout: 600_000
    @warmups 3
    @repeats 20

    test "paired ownership reads in one sandbox snapshot" do
      [a, b] = Enum.map(1..2, fn _ -> insert(:branch) end)
      product = insert(:product)
      categories = Enum.map(1..24, fn _ -> insert(:category) end)
      category_ids = Enum.map(categories, & &1.id)

      assert {:ok, _} = Relations.attach(Repo, a.id, :product, product.id)

      for category <- categories do
        assert {:ok, _} = Relations.attach(Repo, a.id, :category, category.id)
      end

      for category <- Enum.take(categories, 12) do
        assert {:ok, _} = Relations.attach(Repo, b.id, :category, category.id)
      end

      owners = [a.id, b.id]
      shared_id = hd(category_ids)

      pairs = [
        {"product_card", 1,
         fn ->
           if BranchScope.belongs?(Product, a.id, product.id),
             do: {:ok, Repo.get(Product, product.id)},
             else: {:error, :not_found}
         end, fn -> BranchScope.fetch(Product, a.id, product.id) end},
        {"category_coverage", 1,
         fn ->
           actual_owners = SharedOwnership.branches("Category", shared_id)
           Enum.all?(owners, &(&1 in actual_owners))
         end, fn -> Relations.covers?(Repo, "Category", owners, [shared_id]) end},
        {"branch_candidates", length(category_ids),
         fn ->
           ids =
             from(r in subquery(Relations.edges("Category")),
               where: r.from_id == ^a.id and r.to_id in ^category_ids,
               select: r.to_id
             )
             |> Repo.all()

           MapSet.new(ids) == MapSet.new(category_ids)
         end, fn -> Relations.covers?(Repo, "Category", [a.id], category_ids) end}
      ]

      samples =
        Enum.map(pairs, fn {name, size, old, new} ->
          {baseline, candidate} = measure_pair(name, size, old, new)
          assert normalize_result(baseline.result) == normalize_result(candidate.result)
          expected = if name == "product_card", do: [2, 1], else: [1, 1]
          assert Enum.all?(baseline.sql_counts, &(&1 == hd(expected)))
          assert Enum.all?(candidate.sql_counts, &(&1 == List.last(expected)))

          [Map.delete(baseline, :result), Map.delete(candidate, :result)]
        end)
        |> List.flatten()

      report = %{
        fixture: %{
          categories: 24,
          branches: 2,
          warmups: @warmups,
          repeats: @repeats,
          transaction: "one Ecto SQL sandbox transaction"
        },
        environment: %{
          server_sha: System.get_env("RELIX_SERVER_SHA"),
          otp: System.otp_release(),
          elixir: System.version()
        },
        samples: samples,
        limitations: [
          "SQL sandbox plans share a transaction",
          "net process heap memory delta can be negative after garbage collection",
          "no contention or end-to-end request latency"
        ]
      }

      path = System.fetch_env!("RELIX_020_PROFILE_PATH")
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, Jason.encode!(report, pretty: true))
    end

    defp measure_pair(name, size, previous, candidate) do
      Enum.each(1..@warmups, fn _ ->
        previous.()
        candidate.()
      end)

      id = {__MODULE__, make_ref()}
      parent = self()

      :telemetry.attach(
        id,
        [:delivest, :repo, :query],
        fn _, _, metadata, _ ->
          if self() == parent and select?(metadata.query),
            do: send(parent, {:profile_sql, id, metadata.query, metadata.params})
        end,
        nil
      )

      try do
        runs =
          Enum.map(1..@repeats, fn index ->
            if rem(index, 2) == 1 do
              {one_run(previous, id), one_run(candidate, id)}
            else
              new_run = one_run(candidate, id)
              {one_run(previous, id), new_run}
            end
          end)

        baseline = summarize(name, "previous", size, Enum.map(runs, &elem(&1, 0)))
        updated = summarize(name, "candidate", size, Enum.map(runs, &elem(&1, 1)))
        {baseline, updated}
      after
        :telemetry.detach(id)
      end
    end

    defp one_run(operation, id) do
      before_memory = :erlang.process_info(self(), :memory) |> elem(1)
      start = System.monotonic_time()
      result = operation.()
      elapsed = System.convert_time_unit(System.monotonic_time() - start, :native, :microsecond)
      after_memory = :erlang.process_info(self(), :memory) |> elem(1)
      {result, elapsed, after_memory - before_memory, drain(id, [])}
    end

    defp summarize(name, version, size, runs) do
      {result, _, _, queries} = hd(runs)
      times = runs |> Enum.map(&elem(&1, 1)) |> Enum.sort()
      memory = runs |> Enum.map(&elem(&1, 2)) |> Enum.sort()

      %{
        name: name,
        version: version,
        size: size,
        result: result,
        sql_counts: Enum.map(runs, &length(elem(&1, 3))),
        p50_us: percentile(times, 0.5),
        p95_us: percentile(times, 0.95),
        process_memory_delta_p50_bytes: percentile(memory, 0.5),
        process_memory_delta_p95_bytes: percentile(memory, 0.95),
        plans:
          Enum.map(queries, fn {sql, params} ->
            Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> sql, params).rows
            |> hd()
            |> hd()
          end)
      }
    end

    defp normalize_result({:ok, %{id: id}}), do: {:ok, id}
    defp normalize_result(value), do: value

    defp drain(id, queries) do
      receive do
        {:profile_sql, ^id, sql, params} -> drain(id, [{sql, params} | queries])
      after
        0 -> Enum.reverse(queries)
      end
    end

    defp percentile(values, fraction), do: Enum.at(values, ceil(length(values) * fraction) - 1)

    defp select?(sql) when is_binary(sql),
      do: String.starts_with?(String.upcase(String.trim_leading(sql)), "SELECT")

    defp select?(_), do: false
  end
end
