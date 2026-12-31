defmodule Delivest.Net.Suggestions do
  @moduledoc "Staff writes to the branch's recommended product selection."

  alias Delivest.{Audit, Identity, Repo}
  alias Delivest.Net.{BranchScope, Product, Products, SharedOwnership}

  def selected_ids(products), do: for(%Product{suggested: true, id: id} <- products, do: id)

  def change(staff, branch_id, id, action) when action in [:toggle, :remove] do
    Repo.transaction(fn ->
      with {:ok, id} <- Ecto.UUID.cast(id),
           %Product{} = product <- Products.lock_product(id),
           staff = Identity.fresh_staff(staff),
           :ok <- Identity.authorize(staff, "products.update", branch_id),
           true <- BranchScope.belongs?(Product, branch_id, id),
           {:ok, updated} <-
             Products.persist_update(staff, product, %{
               suggested: action == :toggle and not product.suggested
             }) do
        {[updated], staff}
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:not_found)
      end
    end)
    |> publish()
  end

  def replace(staff, branch_id, original_ids, desired_ids)
      when is_list(original_ids) and is_list(desired_ids) do
    Repo.transaction(fn ->
      products = Products.lock_active_branch_products(branch_id)
      desired = MapSet.new(desired_ids)
      changed = Enum.filter(products, &(&1.suggested != MapSet.member?(desired, &1.id)))

      owners =
        SharedOwnership.branches_by_id("Product", Enum.map(changed, & &1.id))
        |> Map.values()
        |> List.flatten()

      SharedOwnership.lock_branches!([branch_id | owners])
      staff = Identity.fresh_staff(staff)

      if Enum.map(products, & &1.id) != Products.active_branch_product_ids(branch_id),
        do: Repo.rollback(:conflict)

      with :ok <- SharedOwnership.authorize(staff, "products.update", [branch_id | owners]),
           :ok <- compare_selection(products, original_ids),
           :ok <- validate_selection(products, desired) do
        updates =
          for product <- changed do
            suggested = MapSet.member?(desired, product.id)

            case Products.persist_update(staff, product, %{suggested: suggested}) do
              {:ok, updated} -> updated
              {:error, reason} -> Repo.rollback(reason)
            end
          end

        {updates, staff}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> publish()
  end

  defp compare_selection(products, original_ids) do
    if MapSet.new(selected_ids(products)) == MapSet.new(original_ids),
      do: :ok,
      else: {:error, :conflict}
  end

  defp validate_selection(products, desired) do
    if MapSet.subset?(desired, MapSet.new(products, & &1.id)),
      do: :ok,
      else: {:error, :invalid_products}
  end

  defp publish({:ok, {updates, staff}}) do
    Products.publish_updates(updates)

    Enum.each(updates, fn {product, _branch_ids} ->
      Audit.record(staff, "product.updated", product, publish: not Repo.in_transaction?())
    end)

    {:ok, Enum.map(updates, &elem(&1, 0))}
  end

  defp publish(error), do: error
end
