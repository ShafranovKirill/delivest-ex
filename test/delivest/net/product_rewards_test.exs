defmodule Delivest.Net.ProductRewardsTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory
  import Ecto.Query

  alias Delivest.Audit.Event
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Net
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
    original_version = version(ctx.branch.id)
    original_events = event_count(ctx.product.id)

    assert {:ok, :done} =
             Repo.transaction(fn ->
               assert {:ok, :ok} = Net.set_products_stars(ctx.editor, ctx.branch.id, attrs(ctx))
               assert {:ok, :stale} = Cachex.get(:menu_cache, key)
               :done
             end)

    assert {:ok, nil} = Cachex.get(:menu_cache, key)
    assert Repo.reload!(ctx.product).stars_price == 25
    assert Repo.reload!(ctx.product).stars_reward == 10
    assert version(ctx.branch.id) == original_version + 1
    assert event_count(ctx.product.id) == original_events + 1
  end

  test "outer rollback discards the nested write and its invalidation", ctx do
    key = cache_key(ctx.branch)
    Cachex.put(:menu_cache, key, :stale)
    original_version = version(ctx.branch.id)
    original_events = event_count(ctx.product.id)

    assert {:error, :discard} =
             Repo.transaction(fn ->
               assert {:ok, :ok} = Net.set_products_stars(ctx.editor, ctx.branch.id, attrs(ctx))
               Repo.rollback(:discard)
             end)

    assert {:ok, :stale} = Cachex.get(:menu_cache, key)
    assert Repo.reload!(ctx.product).stars_price == ctx.product.stars_price
    assert Repo.reload!(ctx.product).stars_reward == ctx.product.stars_reward
    assert version(ctx.branch.id) == original_version
    assert event_count(ctx.product.id) == original_events
  end

  test "multi commit retains deferred invalidation", ctx do
    key = cache_key(ctx.branch)
    Cachex.put(:menu_cache, key, :stale)

    multi =
      Ecto.Multi.new()
      |> Ecto.Multi.run(:rewards, fn _repo, _changes ->
        Net.set_products_stars(ctx.editor, ctx.branch.id, attrs(ctx))
      end)

    assert {:ok, %{rewards: :ok}} = Repo.transaction(multi)
    assert {:ok, nil} = Cachex.get(:menu_cache, key)
  end

  test "shared two-product batch bumps each owner once and preserves unrelated cache", ctx do
    shared = insert(:branch)
    unrelated = insert(:branch)
    second = insert_branch_product(ctx.branch.id)
    insert(:staff_branch, staff: ctx.editor, branch: shared)

    {:ok, _} =
      Delivest.Relations.create_relation(Repo, "Branch", shared.id, "Product", ctx.product.id)

    owner_versions = %{ctx.branch.id => version(ctx.branch.id), shared.id => version(shared.id)}
    unrelated_version = version(unrelated.id)
    events_before = event_count(ctx.product.id) + event_count(second.id)

    for branch <- [ctx.branch, shared, unrelated] do
      Cachex.put(:menu_cache, cache_key(branch), :stale)
    end

    batch = %{
      ctx.product.id => %{"stars_price" => "25", "stars_reward" => "10"},
      second.id => %{"stars_price" => "30", "stars_reward" => "12"}
    }

    assert {:ok, :ok} = Net.set_products_stars(ctx.editor, ctx.branch.id, batch)
    assert %{stars_price: 25, stars_reward: 10} = Repo.reload!(ctx.product)
    assert %{stars_price: 30, stars_reward: 12} = Repo.reload!(second)
    assert version(ctx.branch.id) == owner_versions[ctx.branch.id] + 1
    assert version(shared.id) == owner_versions[shared.id] + 1
    assert version(unrelated.id) == unrelated_version
    assert event_count(ctx.product.id) + event_count(second.id) == events_before + 2
    assert {:ok, nil} = Cachex.get(:menu_cache, cache_key(ctx.branch))
    assert {:ok, nil} = Cachex.get(:menu_cache, cache_key(shared))
    assert {:ok, :stale} = Cachex.get(:menu_cache, cache_key(unrelated))
  end

  defp attrs(ctx),
    do: %{ctx.product.id => %{"stars_price" => "25", "stars_reward" => "10"}}

  defp cache_key(branch), do: {:branch_catalog, branch.id, branch.catalog_version}

  defp version(branch_id), do: Repo.get!(Branch, branch_id).catalog_version

  defp event_count(product_id) do
    Repo.aggregate(
      from(e in Event, where: e.subject_id == ^product_id and e.action == "product.updated"),
      :count,
      :id
    )
  end
end
