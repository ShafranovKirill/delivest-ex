defmodule Delivest.RelationsReadProviderTest do
  use ExUnit.Case, async: true
  import Relix.Relations.ContractTest

  alias Delivest.Relations.{Context, Directory, Ownership, Reads}
  alias Relix.Relations.Sets

  @branch "11111111-1111-4111-8111-111111111111"
  @product "22222222-2222-4222-8222-222222222222"
  @other_branch "33333333-3333-4333-8333-333333333333"
  @key {:ownership, :branch_products}

  defmodule RepoStub do
    def all(%Ecto.Query{distinct: nil}) do
      if Process.get(:relation_outage),
        do: raise(DBConnection.ConnectionError, message: "offline")

      Process.get(:relation_rows, [])
    end

    def all(%Ecto.Query{}), do: Process.get(:relation_union_rows, [])
    def exists?(_query), do: Process.get(:relation_exists, false)
  end

  test "direct provider calls require the service context" do
    assert {:error, :forbidden} = Ownership.read(%{}, %{})
    assert {:error, :forbidden} = Ownership.load_set(%{}, %{})
    assert {:error, :forbidden} = Ownership.command(Context.service(RepoStub), %{})

    assert {:error, :forbidden} =
             Context.authorize(%{Context.service(RepoStub) | actor: nil}, :service)

    request = %{
      key: @key,
      version: 2,
      scope: :installation,
      order: [{:target_id, :asc, :last}],
      operation: {:grouped, [{:branch, @branch}]},
      items_max: 4096
    }

    assert {:error, :forbidden} = Ownership.load_set(%{}, request)

    assert {:error, :forbidden} =
             Ownership.read(%{}, %{
               key: @key,
               version: 2,
               scope: :installation,
               order: [{:target_id, :asc, :last}],
               filters: %{},
               operation: {:exists, {:branch, @branch}, {:product, @product}}
             })

    assert {:error, :forbidden} = Reads.grouped(String, @key, [])
  end

  test "empty groups and typed existence are explicit" do
    ctx = Context.service(RepoStub)

    assert {:ok, %{{:branch, @branch} => []}} =
             Sets.load(Directory, ctx, @key, :grouped, [{:branch, @branch}])

    Process.put(:relation_exists, true)
    assert {:ok, true} = Reads.exists(RepoStub, @key, @branch, @product)
    assert {:error, :invalid_input} = Reads.exists(RepoStub, @key, <<0::128>>, @product)

    Process.put(:relation_exists, :unknown)
    assert {:error, :invalid_reply} = Reads.exists(RepoStub, @key, @branch, @product)

    assert {:error, :invalid_input} =
             Ownership.read(ctx, %{
               key: @key,
               version: 2,
               scope: :installation,
               order: [],
               filters: %{},
               operation: {:exists, {:branch, @branch}, {:product, @product}}
             })
  end

  test "overflow takes precedence over duplicate target validation" do
    Process.put(:relation_rows, List.duplicate(@product, 4097))
    assert {:error, :unavailable} = Reads.grouped(RepoStub, @key, [@branch])
  end

  test "source limit is applied before duplicates are removed" do
    ctx = Context.service(RepoStub)
    source = {:branch, @branch}

    assert {:ok, %{^source => []}} =
             Sets.load(Directory, ctx, @key, :grouped, List.duplicate(source, 256))

    assert {:error, :invalid_input} =
             Sets.load(Directory, ctx, @key, :grouped, List.duplicate(source, 257))
  end

  test "4096 distinct items remain complete and ordered" do
    ids =
      for i <- 1..4096 do
        "22222222-2222-4222-8222-" <> String.pad_leading(Integer.to_string(i), 12, "0")
      end

    Process.put(:relation_rows, ids)
    assert {:ok, %{{:branch, @branch} => targets}} = Reads.grouped(RepoStub, @key, [@branch])
    assert targets == Enum.map(ids, &{:product, &1})
  end

  test "a single source requires canonical scalar targets in strictly increasing order" do
    for rows <- [
          ["AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"],
          [{@branch, @product}],
          [@product, @branch],
          [@product, @product]
        ] do
      Process.put(:relation_rows, rows)
      assert {:error, :invalid_reply} = Reads.grouped(RepoStub, @key, [@branch])
    end
  end

  test "a single product returns ordered branch owners" do
    Process.put(:relation_rows, [@branch, @other_branch])

    assert Reads.grouped(RepoStub, {:ownership, :product_owners}, [@product]) ==
             {:ok, %{{:product, @product} => [{:branch, @branch}, {:branch, @other_branch}]}}
  end

  test "multiple sources retain empty groups and reject pairs outside the request" do
    branches = [@other_branch, @branch]
    Process.put(:relation_rows, [{@branch, @product}])

    assert Reads.grouped(RepoStub, @key, branches) ==
             {:ok,
              %{{:branch, @branch} => [{:product, @product}], {:branch, @other_branch} => []}}

    foreign_branch = "44444444-4444-4444-8444-444444444444"
    Process.put(:relation_rows, [{@branch, @product}, {foreign_branch, @product}])
    assert {:error, :invalid_reply} = Reads.grouped(RepoStub, @key, branches)
  end

  test "malformed database rows and storage failures are explicit errors" do
    older = "11111111-1111-4111-8111-111111111111"
    Process.put(:relation_union_rows, [@product, older])
    assert {:error, :invalid_reply} = Reads.union(RepoStub, @key, [@branch])

    Process.put(:relation_outage, true)
    assert {:error, :unavailable} = Reads.grouped(RepoStub, @key, [@branch])
  end

  test "Relix contracts validate direct existence and complete sets" do
    ctx = Context.service(RepoStub)
    {:ok, question} = Relix.Relations.lookup(Directory, @key)
    source = {:branch, @branch}
    target = {:product, @product}
    Process.put(:relation_rows, [@product])
    Process.put(:relation_union_rows, [@product])
    Process.put(:relation_exists, true)

    assert_sets(question, [source], %{grouped: %{source => [target]}, union: [target]}, fn action,
                                                                                           refs ->
      Sets.load(Directory, ctx, @key, action, refs)
    end)

    assert_reads(
      question,
      [{source, %{kind: :direct}, [%{target: target, fields: %{}}]}],
      fn operation ->
        Relix.Relations.read(Directory, ctx, %{key: @key, scope: :installation}, operation)
      end,
      target
    )
  end
end
