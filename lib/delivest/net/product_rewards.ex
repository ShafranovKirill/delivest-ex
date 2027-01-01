defmodule Delivest.Net.ProductRewards do
  @moduledoc "Catalog command for a batch of product loyalty fields."

  alias Delivest.{Audit, Identity, Repo}
  alias Delivest.Net.{Catalogs, Product, SharedOwnership}

  def set_product(staff, branch_id, product_id, attrs) do
    with {:ok, [saved]} <- update(staff, branch_id, %{product_id => attrs}),
         do: {:ok, saved}
  end

  def set_products(staff, branch_id, products) when is_map(products) do
    with {:ok, _} <- update(staff, branch_id, products), do: {:ok, :ok}
  end

  defp update(staff, branch_id, products) do
    Repo.transaction(fn ->
      rows = SharedOwnership.lock!(Product, Map.keys(products))
      owners_by_id = SharedOwnership.branches_by_id("Product", Enum.map(rows, & &1.id))
      owners = Enum.map(rows, &Map.fetch!(owners_by_id, &1.id))
      ids = Enum.uniq([branch_id | List.flatten(owners)])
      SharedOwnership.lock_branches!(ids)
      actor = Identity.fresh_staff(staff)

      unless Enum.all?(owners, &(branch_id in &1)) and
               SharedOwnership.authorize(actor, "promotions.update", ids) == :ok,
             do: Repo.rollback(:forbidden)

      policy = Application.get_env(:delivest, :catalog_product_rewards_policy)

      if rows != [] and
           (not is_atom(policy) or not Code.ensure_loaded?(policy) or
              not function_exported?(policy, :available?, 1) or
              policy.available?(branch_id) != true),
         do: Repo.rollback(:points_unavailable)

      saved =
        Enum.map(rows, fn row ->
          attrs = products |> Map.fetch!(row.id) |> Map.take(["stars_price", "stars_reward"])

          with {:ok, product} <- Repo.update(Product.changeset(row, attrs)),
               {:ok, event} <- Audit.record(actor, "product.updated", product, publish: false) do
            Repo.after_commit(
              {:audit_event, event.id},
              event,
              fn _, latest -> latest end,
              &Audit.publish/1
            )

            product
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)

      if saved != [] do
        Catalogs.bump_versions(ids)
        Catalogs.invalidate_menu_caches(ids)
      end

      saved
    end)
  end
end
