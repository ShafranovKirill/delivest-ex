defmodule Delivest.Net.SharedOwnership do
  @moduledoc "Authorization for records linked to more than one branch."

  import Ecto.Query

  alias Delivest.{Identity, Relations, Repo}

  def branches(type, id),
    do: Relations.list_source_ids(type, id, "Branch") |> Enum.uniq() |> Enum.sort()

  def branches_by_id(_type, []), do: %{}

  def branches_by_id(type, ids) when is_list(ids) do
    ids = Enum.uniq(ids)

    owners =
      from(o in subquery(Relations.owners_query(type)),
        where: o.id in ^ids,
        select: {o.id, o.owner_ids}
      )
      |> Repo.all()
      |> Map.new()

    Map.new(ids, &{&1, Map.get(owners, &1, [])})
  end

  def lock!(schema, ids) do
    unless Repo.in_transaction?(), do: raise(ArgumentError, "target locks require a transaction")
    ids = Enum.uniq(ids)
    unless Enum.all?(ids, &(Relations.uuid(&1) == {:ok, &1})), do: Repo.rollback(:forbidden)

    rows =
      Repo.all(from row in schema, where: row.id in ^ids, order_by: row.id, lock: "FOR UPDATE")

    if length(rows) != length(ids) or Enum.any?(rows, &Map.get(&1, :deleted_at)),
      do: Repo.rollback(:forbidden)

    rows
  end

  def lock_branches!(ids) do
    unless Repo.in_transaction?(), do: raise(ArgumentError, "branch locks require a transaction")
    ids = Enum.uniq(ids)
    unless Enum.all?(ids, &(Relations.uuid(&1) == {:ok, &1})), do: Repo.rollback(:forbidden)
    locked = Delivest.Net.Catalogs.lock_branches(ids)
    if length(locked) != length(ids), do: Repo.rollback(:forbidden)
    :ok
  end

  def snapshot(%schema{} = row) do
    {:ok, type} = Relations.target_type(schema.__schema__(:source))
    %{row | owner_snapshot: branches(type, row.id)}
  end

  def current!(%schema{} = previous, neighbors \\ []) do
    rows = lock!(schema, [previous.id | Enum.reject(neighbors, &is_nil/1)])
    current = Enum.find(rows, &(&1.id == previous.id))
    fields = schema.__schema__(:fields)
    owners = snapshot(current).owner_snapshot

    if Map.take(previous, fields) != Map.take(current, fields) or
         previous.owner_snapshot not in [nil, owners],
       do: Repo.rollback(:conflict)

    {current, owners}
  end

  def authorize(staff, permission, type, id), do: authorize(staff, permission, branches(type, id))

  def authorize(staff, permission, ids) do
    case ids do
      [] ->
        if Identity.can?(staff, "admin"), do: :ok, else: {:error, :forbidden}

      branch_ids ->
        if Enum.all?(branch_ids, &(Identity.authorize(staff, permission, &1) == :ok)),
          do: :ok,
          else: {:error, :forbidden}
    end
  end

  def write(branch_ids, fun) when is_list(branch_ids) and is_function(fun, 0) do
    Repo.transaction(fn ->
      case fun.() do
        {:ok, value} ->
          Delivest.Net.Catalogs.bump_versions(branch_ids)
          value

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  def write(:all, fun) when is_function(fun, 0) do
    Repo.transaction(fn ->
      case fun.() do
        {:ok, value} ->
          Delivest.Net.Catalogs.bump_all_versions()
          value

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end
end
