defmodule Delivest.Net.StopsTransactionTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Net.Stops
  alias Delivest.Repo

  setup do
    branch = insert(:branch)
    product = insert_branch_product(branch.id)
    Phoenix.PubSub.subscribe(Delivest.PubSub, "branch_products:#{branch.id}")
    Cachex.put(:stop_cache, branch.id, :stale)
    %{branch: branch, product: product}
  end

  test "nested external stop commit publishes after the outer commit", ctx do
    assert {:ok, :done} =
             Repo.transaction(fn ->
               assert {:ok, true} = Stops.replace_external(ctx.branch.id, :crm, [ctx.product.id])
               assert {:ok, :stale} = Cachex.get(:stop_cache, ctx.branch.id)
               refute_receive :stops_changed
               :done
             end)

    assert_receive :stops_changed
    assert {:ok, nil} = Cachex.get(:stop_cache, ctx.branch.id)
    assert MapSet.member?(Stops.stopped_ids(ctx.branch.id), ctx.product.id)
  end

  test "outer rollback discards external stop invalidation", ctx do
    assert {:error, :discard} =
             Repo.transaction(fn ->
               assert {:ok, true} = Stops.replace_external(ctx.branch.id, :crm, [ctx.product.id])
               Repo.rollback(:discard)
             end)

    refute_receive :stops_changed
    assert {:ok, :stale} = Cachex.get(:stop_cache, ctx.branch.id)
    assert Repo.aggregate(Delivest.Net.ProductStop, :count, :id) == 0
  end
end
