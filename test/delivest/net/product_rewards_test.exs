defmodule Delivest.Net.ProductRewardsTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Net.ProductRewards
  alias Delivest.Repo

  setup do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      loyalty: %LoyaltySettings{enabled: true}
    })

    product = insert_branch_product(branch.id)
    editor = insert(:staff, role: insert(:role, permissions: ["promotions.update"]))
    insert(:staff_branch, staff: editor, branch: branch)
    %{branch: branch, product: product, editor: editor}
  end

  test "nested commit invalidates the catalog after the outer commit", ctx do
    key = cache_key(ctx.branch)
    Cachex.put(:menu_cache, key, :stale)

    assert {:ok, :done} =
             Repo.transaction(fn ->
               assert {:ok, :ok} = ProductRewards.set_products(ctx.editor, ctx.branch.id, attrs(ctx))
               assert {:ok, :stale} = Cachex.get(:menu_cache, key)
               :done
             end)

    assert {:ok, nil} = Cachex.get(:menu_cache, key)
    assert Repo.reload!(ctx.product).stars_reward == 10
  end

  test "outer rollback discards the nested write and its invalidation", ctx do
    key = cache_key(ctx.branch)
    Cachex.put(:menu_cache, key, :stale)

    assert {:error, :discard} =
             Repo.transaction(fn ->
               assert {:ok, :ok} = ProductRewards.set_products(ctx.editor, ctx.branch.id, attrs(ctx))
               Repo.rollback(:discard)
             end)

    assert {:ok, :stale} = Cachex.get(:menu_cache, key)
    assert Repo.reload!(ctx.product).stars_reward == ctx.product.stars_reward
  end

  test "multi commit retains deferred invalidation", ctx do
    key = cache_key(ctx.branch)
    Cachex.put(:menu_cache, key, :stale)

    multi =
      Ecto.Multi.new()
      |> Ecto.Multi.run(:rewards, fn _repo, _changes ->
        ProductRewards.set_products(ctx.editor, ctx.branch.id, attrs(ctx))
      end)

    assert {:ok, %{rewards: :ok}} = Repo.transaction(multi)
    assert {:ok, nil} = Cachex.get(:menu_cache, key)
  end

  defp attrs(ctx), do: %{ctx.product.id => %{"stars_reward" => "10"}}

  defp cache_key(branch), do: {:branch_catalog, branch.id, branch.catalog_version}
end
