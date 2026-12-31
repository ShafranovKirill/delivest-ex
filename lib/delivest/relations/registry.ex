defmodule Delivest.Relations.Registry do
  @moduledoc """
  Directed catalog ownership contracts. Domain commands authorize all affected
  owners and publish after commit. Trusted imports use the same endpoint checks.
  """

  @common %{
    source: "branches",
    source_delete: :keep_on_soft_delete,
    cardinality: :many_to_many,
    authorization: :all_affected_branches_or_admin_if_unowned
  }

  @pairs %{
    {"Branch", "Product"} =>
      Map.merge(@common, %{
        target: "products",
        target_delete: :keep_on_soft_delete,
        notify: [:menu, :dependent_stories]
      }),
    {"Branch", "Category"} =>
      Map.merge(@common, %{
        target: "categories",
        target_delete: :detach_on_delete,
        notify: [:menu]
      }),
    {"Branch", "Stock"} =>
      Map.merge(@common, %{target: "stocks", target_delete: :detach_on_delete, notify: [:stories]})
  }

  @target_types Map.new(@pairs, fn {{_, type}, contract} -> {contract.target, type} end)

  def fetch(from_type, to_type), do: Map.fetch(@pairs, {from_type, to_type})
  def target_type(table), do: Map.fetch(@target_types, table)
end
