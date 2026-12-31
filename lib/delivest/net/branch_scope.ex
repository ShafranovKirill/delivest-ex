defmodule Delivest.Net.BranchScope do
  import Ecto.Query

  alias Delivest.Net.{Category, Product, Stock}
  alias Delivest.{Relations, Repo}
  alias Delivest.Relations.EntityRelation

  def fetch(schema, branch_id, id, opts \\ []) do
    with {:ok, uuid} <- Relations.uuid(id),
         true <- belongs?(schema, branch_id, uuid),
         record when not is_nil(record) <- Repo.get(schema, uuid),
         false <- deleted?(record) do
      {:ok, Repo.preload(record, preloads(schema, branch_id, Keyword.get(opts, :preload, [])))}
    else
      _ -> {:error, :not_found}
    end
  end

  def preloads(Product, branch_id, requested) do
    categories =
      from(c in Category,
        join: r in EntityRelation,
        on:
          r.to_id == c.id and r.to_entity_type == "Category" and
            r.from_entity_type == "Branch" and r.from_id == ^branch_id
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
    case Relations.target_type(schema.__schema__(:source)) do
      {:ok, type} -> Relations.related?("Branch", branch_id, type, id)
      :error -> false
    end
  end

  def belongs?(_schema, _branch_id, _id), do: false

  defp deleted?(%{deleted_at: %DateTime{}}), do: true
  defp deleted?(_record), do: false
end
