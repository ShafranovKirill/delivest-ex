defmodule Delivest.Relations.Demo do
  @moduledoc "Restricted catalog ownership access for the local demo menu."

  import Ecto.Query
  alias Delivest.Net.Product
  alias Delivest.Relations.{Context, Directory, EntityRelation, Ownership, Query}

  @types ["Category", "Product", "Stock"]

  def backup_rows(repo, branch_ids) when is_list(branch_ids) do
    :ok = Context.authorize(Context.service(repo), :service)
    ids = Enum.map(branch_ids, &uuid!/1)

    Enum.each(@types, &checked_pair!(&1, :grouped))

    repo.all(
      from r in EntityRelation,
        where: r.from_entity_type == "Branch" and r.from_id in ^ids,
        where: r.to_entity_type in ^@types,
        order_by: [asc: r.from_id, asc: r.to_entity_type, asc: r.to_id],
        select: r
    )
  end

  def active_products(repo, branch_id, ids) when is_list(ids) do
    :ok = Context.authorize(Context.service(repo), :service)
    checked_pair!("Product", :grouped)
    branch_id = uuid!(branch_id)
    ids = Enum.map(ids, &uuid!/1)

    repo.all(
      from p in Product,
        join: r in subquery(Query.edges("Product")),
        on: r.from_id == ^branch_id and r.to_id == p.id,
        where: p.id in ^ids and p.is_active and is_nil(p.deleted_at)
    )
  end

  defp checked_pair!(type, action) do
    pair = Ownership.pair(type) || raise ArgumentError, "unsupported ownership target"
    {:ok, definition} = Relix.Relations.lookup(Directory, {:ownership, pair.forward})

    true =
      definition.scope == :installation and definition.from == :branch and
        definition.to == pair.type

    {:ok, _} = Relix.Relations.operation(definition, action)
    pair
  end

  defp uuid!(id) do
    case EntityRelation.uuid(id) do
      {:ok, normalized} -> normalized
      :error -> raise ArgumentError, "invalid ownership ID"
    end
  end
end
