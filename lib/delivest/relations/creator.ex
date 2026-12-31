defmodule Delivest.Relations.Creator do
  @moduledoc false

  alias Delivest.Relations.{Command, Context}

  @types %{
    branch_products: :product,
    branch_categories: :category,
    branch_stocks: :stock
  }
  @sources %{
    branch_products: "products",
    branch_categories: "categories",
    branch_stocks: "stocks"
  }

  def insert_and_attach(changeset, repo, staff, branch_id, key) when is_map_key(@types, key) do
    with true <- repo.in_transaction?(),
         true <- source_matches?(changeset, key) do
      repo.transact(fn ->
        case repo.insert(changeset) do
          {:ok, entity} -> attach_or_rollback(repo, staff, branch_id, key, entity)
          {:error, reason} -> repo.rollback(reason)
        end
      end)
    else
      false -> {:error, :forbidden}
    end
  end

  def insert_and_attach(_, _, _, _, _), do: {:error, :forbidden}

  defp attach_or_rollback(repo, staff, branch_id, key, entity) do
    proof = make_ref()
    Process.put({__MODULE__, proof}, {repo, Map.fetch!(@types, key), entity.id})

    try do
      case Command.command(Context.creator(repo, staff, branch_id, entity.id, proof), %{
             key: key,
             from: branch_id,
             to: entity.id,
             action: {:attach, :preserve}
           }) do
        {:ok, _} -> {:ok, entity}
        {:error, reason} -> repo.rollback(reason)
      end
    after
      Process.delete({__MODULE__, proof})
    end
  end

  def valid?(proof, repo, type, id) when is_reference(proof) do
    Process.get({__MODULE__, proof}) == {repo, type, id}
  end

  def valid?(_, _, _, _), do: false

  defp source_matches?(%Ecto.Changeset{data: %{__struct__: schema}}, key) do
    function_exported?(schema, :__schema__, 1) and
      schema.__schema__(:source) == Map.fetch!(@sources, key)
  end

  defp source_matches?(_, _), do: false
end
