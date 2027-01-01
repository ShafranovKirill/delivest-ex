defmodule Delivest.Relations020ContractTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory
  import Relix.Relations.ContractTest

  alias Delivest.Relations
  alias Delivest.Relations.{Context, Directory, Reads}

  test "complete branch ownership agrees with independently recorded facts" do
    [a, b, empty] = Enum.map(1..3, fn _ -> insert(:branch) end)
    [x, y, other] = Enum.map(1..3, fn _ -> insert(:category) end)
    facts = [{a.id, x.id}, {a.id, y.id}, {b.id, y.id}]

    for {branch, category} <- facts do
      assert {:ok, _} = Relations.attach(Repo, branch, :category, category)
    end

    {:ok, question} = Relix.Relations.lookup(Directory, {:ownership, :branch_categories})
    sources = Enum.map([a, b, empty], &{:branch, &1.id})

    oracle = fn selected ->
      {:ok,
       Map.new(selected, fn {:branch, branch} = source ->
         targets =
           facts
           |> Enum.filter(&(elem(&1, 0) == branch))
           |> Enum.map(&{:category, elem(&1, 1)})
           |> Enum.sort()

         {source, targets}
       end)}
    end

    run = fn selected -> Reads.grouped(Repo, question.key, Enum.map(selected, &elem(&1, 1))) end

    assert_complete(question, [sources, [hd(sources)], [List.last(sources)]],
      oracle: oracle,
      run: run
    )

    [source_a, source_b, source_empty] = sources
    good = oracle.(sources)
    {:ok, groups} = good
    xref = {:category, x.id}
    yref = {:category, y.id}
    extra = {:category, other.id}

    assert_rejects_mutations(
      question,
      [
        {sources,
         [
           lost: fn _ -> {:ok, Map.update!(groups, source_a, &List.delete(&1, xref))} end,
           substituted: fn _ -> {:ok, Map.put(groups, source_a, [extra, yref] |> Enum.sort())} end,
           extra: fn _ -> {:ok, Map.update!(groups, source_b, &[extra | &1])} end,
           moved: fn _ ->
             {:ok,
              groups
              |> Map.put(source_a, [yref])
              |> Map.put(source_b, [xref, yref] |> Enum.sort())}
           end,
           missing_empty_group: fn _ -> {:ok, Map.delete(groups, source_empty)} end
         ]}
      ],
      oracle: oracle,
      run: run
    )

    assert {:error, :forbidden} = Delivest.Relations.Ownership.load_set(%{}, %{})
    assert {:error, :forbidden} = Delivest.Relations.Ownership.command(%{}, %{})
  end

  test "bounded search respects all and any, deduplicates sources and rejects bad context" do
    [a, b] = Enum.map(1..2, fn _ -> insert(:branch) end)
    [x, y, other] = Enum.map(1..3, fn _ -> insert(:category) end)

    for {branch, category} <- [{a, x}, {a, y}, {b, y}] do
      assert {:ok, _} = Relations.attach(Repo, branch.id, :category, category.id)
    end

    key = {:ownership, :branch_categories}
    sources = [{:branch, a.id}, {:branch, b.id}]
    candidates = [{:category, x.id}, {:category, y.id}, {:category, other.id}]

    search = fn ctx, src, targets, mode ->
      Relix.Relations.Search.run(Directory, ctx, key, %{
        sources: src,
        targets: targets,
        mode: mode,
        result: :complete
      })
    end

    y_id = y.id
    assert {:ok, [{:category, ^y_id}]} = search.(Context.service(Repo), sources, candidates, :all)
    assert {:ok, any} = search.(Context.service(Repo), sources, candidates, :any)
    assert any == Enum.sort([{:category, x.id}, {:category, y.id}])

    assert {:ok, [{:category, ^y_id}]} =
             search.(Context.service(Repo), sources ++ sources, candidates, :all)

    assert {:ok, []} = search.(Context.service(Repo), [], candidates, :any)
    assert {:ok, []} = search.(Context.service(Repo), [hd(sources)], [], :any)
    assert {:error, :forbidden} = search.(%{}, sources, candidates, :all)
  end

  test "coverage and preloaded owner sequences reject incomplete or malformed claims" do
    [a, b, empty] = Enum.map(1..3, fn _ -> insert(:branch) end)
    product = insert(:product)
    category = insert(:category)

    for {type, target} <- [product: product, category: category], branch <- [a, b] do
      assert {:ok, _} = Relations.attach(Repo, branch.id, type, target.id)
    end

    owners = Enum.sort([a.id, b.id])
    assert Relations.covers?(Repo, "Product", owners, [product.id])
    assert Relations.covers?(Repo, "Category", owners, [category.id])
    assert Relations.covers?(Repo, "Category", owners, [])
    refute Relations.covers?(Repo, "Category", [], [])
    refute Relations.covers?(Repo, "Category", [empty.id], [category.id])
    refute Relations.covers?(Repo, "Product", owners, [Ecto.UUID.generate()])
    refute Relations.covers?(Repo, "Category", owners, [String.replace(category.id, "-", "")])

    for {type, target_id} <- [{"Product", product.id}, {"Category", category.id}] do
      assert Relations.valid_owner_snapshot?(type, target_id, owners)
      refute Relations.valid_owner_snapshot?(type, target_id, Enum.reverse(owners))
      refute Relations.valid_owner_snapshot?(type, target_id, owners ++ [hd(owners)])
      refute Relations.valid_owner_snapshot?(type, target_id, ["invalid"])
    end

    assert {:error, :forbidden} =
             Delivest.Relations.Ownership.authorize_projection(make_ref(), %{})
  end

  test "coverage above the search bound still checks the final candidate" do
    branch = insert(:branch)
    categories = Enum.map(1..257, fn _ -> insert(:category) end)
    ids = Enum.map(categories, & &1.id)

    for id <- ids do
      assert {:ok, _} = Relations.attach(Repo, branch.id, :category, id)
    end

    assert Relations.covers?(Repo, "Category", [branch.id], ids)
    last_missing = Ecto.UUID.generate()
    refute Relations.covers?(Repo, "Category", [branch.id], tl(ids) ++ [last_missing])
  end
end
