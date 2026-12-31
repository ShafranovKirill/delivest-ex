defmodule Delivest.Relations.Query do
  @moduledoc "Restricted composable SQL for catalog ownership."

  import Ecto.Query
  alias Delivest.Relations.{Context, Directory, EntityRelation, Ownership, Reads}
  alias Delivest.Repo

  def edges(target_type) do
    pair = checked_pair!(target_type, :grouped)
    type = Macro.camelize(Atom.to_string(pair.type))

    from er in EntityRelation,
      where: er.from_entity_type == "Branch" and er.to_entity_type == ^type,
      select: %{from_id: er.from_id, to_id: er.to_id}
  end

  def owners_query(target_type) do
    pair = checked_pair!(target_type, :grouped)
    type = Macro.camelize(Atom.to_string(pair.type))
    {:ok, reverse} = Relix.Relations.lookup(Directory, {:ownership, pair.reverse})
    {:ok, _} = Relix.Relations.operation(reverse, :grouped)
    true = reverse.scope == :installation and reverse.from == pair.type and reverse.to == :branch

    from er in EntityRelation,
      where: er.from_entity_type == "Branch" and er.to_entity_type == ^type,
      group_by: er.to_id,
      select: %{
        id: er.to_id,
        owner_ids:
          type(fragment("array_agg(? ORDER BY ?)", er.from_id, er.from_id), {:array, :binary_id})
      }
  end

  def owners_by_id(target_type, ids) when is_list(ids) do
    pair = checked_pair!(target_type, :grouped)
    {:ok, reverse} = Relix.Relations.lookup(Directory, {:ownership, pair.reverse})
    {:ok, profile} = Relix.Relations.operation(reverse, :grouped)
    true = reverse.scope == :installation and reverse.from == pair.type and reverse.to == :branch
    normalized = Enum.map(ids, &uuid!/1)

    cond do
      normalized == [] ->
        %{}

      length(normalized) <= profile.limits.sources_max ->
        case Reads.grouped(Repo, {:ownership, pair.reverse}, normalized) do
          {:ok, groups} ->
            Map.new(normalized, fn id ->
              {id, groups |> Map.fetch!({pair.type, id}) |> Enum.map(&elem(&1, 1))}
            end)

          {:error, reason} ->
            raise "ownership read failed: #{inspect(reason)}"
        end

      true ->
        rows =
          from(owner in subquery(owners_query(target_type)), where: owner.id in ^normalized)
          |> Repo.all()

        owners = Map.new(rows, fn %{id: id, owner_ids: branches} -> {id, branches} end)
        Map.new(normalized, fn id -> {id, Map.get(owners, id, [])} end)
    end
  end

  def branch_targets_query(target_type, branch_ids) when is_list(branch_ids) do
    checked_pair!(target_type, :union)
    ids = Enum.map(branch_ids, &uuid!/1)

    from er in subquery(edges(target_type)),
      where: er.from_id in ^ids,
      select: er.to_id,
      distinct: true,
      order_by: er.to_id
  end

  def branch_membership_query(target_type, branch_id) do
    checked_pair!(target_type, :grouped)
    id = uuid!(branch_id)
    from er in subquery(edges(target_type)), where: er.from_id == ^id, select: er.to_id
  end

  defp checked_pair!(target_type, action) do
    pair = Ownership.pair(target_type)
    if is_nil(pair), do: raise(ArgumentError, "unsupported ownership target")
    :ok = Context.authorize(Context.service(Repo), :service)
    {:ok, definition} = Relix.Relations.lookup(Directory, {:ownership, pair.forward})

    true =
      definition.scope == :installation and definition.from == :branch and
        definition.to == pair.type

    {:ok, _profile} = Relix.Relations.operation(definition, action)
    pair
  end

  defp uuid!(id) do
    case EntityRelation.uuid(id) do
      {:ok, normalized} -> normalized
      :error -> raise ArgumentError, "invalid ownership source"
    end
  end
end
