defmodule Delivest.Net.BranchScope do
  import Ecto.Query

  alias Delivest.Net.{Category, Product, Stock}
  alias Delivest.{Relations, Repo}

  def fetch(schema, branch_id, id, opts \\ []) do
    with {:ok, branch_uuid} <- Relations.uuid(branch_id),
         {:ok, uuid} <- Relations.uuid(id),
         record when not is_nil(record) <- scoped_get(schema, branch_uuid, uuid),
         false <- deleted?(record) do
      {:ok, Repo.preload(record, preloads(schema, branch_id, Keyword.get(opts, :preload, [])))}
    else
      _ -> {:error, :not_found}
    end
  end

  defp scoped_get(schema, branch_id, uuid) when schema in [Product, Category, Stock] do
    with {:ok, type} <- Relations.target_type(schema.__schema__(:source)) do
      schema
      |> where([row], row.id == ^uuid)
      |> where([row], row.id in subquery(Relations.branch_membership_query(type, branch_id)))
      |> Repo.one()
    else
      _ -> nil
    end
  end

  defp scoped_get(_schema, _branch_id, _uuid), do: nil

  def preloads(Product, branch_id, requested) do
    categories =
      from(c in Category,
        where: c.id in subquery(Relations.branch_targets_query("Category", [branch_id]))
      )

    requested = List.wrap(requested)

    if :category in requested do
      Enum.reject(requested, &(&1 == :category)) ++ [category: categories]
    else
      requested
    end
  end

  def preloads(_schema, _branch_id, requested), do: requested

  def belongs?(_schema, nil, _id), do: false

  def belongs?(schema, branch_id, id) when schema in [Product, Category, Stock] do
    type = %{Product => :product, Category => :category, Stock => :stock}[schema]
    Relations.member?(branch_id, type, id)
  end

  def belongs?(_schema, _branch_id, _id), do: false

  defp deleted?(%{deleted_at: %DateTime{}}), do: true
  defp deleted?(_record), do: false
end
