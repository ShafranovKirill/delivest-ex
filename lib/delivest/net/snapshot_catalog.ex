defmodule Delivest.Net.SnapshotCatalog do
  @moduledoc "Catalog record persistence used by an already validated site snapshot transaction."

  import Ecto.Query

  alias Delivest.Identity
  alias Delivest.Relations
  alias Delivest.Net.{Catalogs, Category, Product, SharedOwnership}
  alias Delivest.Repo

  # Missing UUIDs are insertions. Abort via the snapshot boundary so uploaded
  # objects are cleaned up before the transaction rolls back.
  def lock_catalog!(product_ids, group_ids, category_ids) do
    unless Repo.in_transaction?(), do: throw({:snapshot_abort, :forbidden})

    products = lock_existing!(Product, product_ids)
    Catalogs.lock_modifier_groups(group_ids)
    categories = lock_existing!(Category, category_ids)
    %{Product => products, Category => categories}
  end

  defp lock_existing!(schema, ids) do
    rows = Repo.all(from r in schema, where: r.id in ^ids, order_by: r.id, lock: "FOR UPDATE")
    if Enum.any?(rows, &Map.get(&1, :deleted_at)), do: throw({:snapshot_abort, :forbidden})
    {:ok, type} = Relations.target_type(schema.__schema__(:source))
    owners = SharedOwnership.branches_by_id(type, Enum.map(rows, & &1.id))

    Map.new(rows, fn row ->
      {row.id, %{row | owner_snapshot: Map.fetch!(owners, row.id)}}
    end)
  end

  def put_category(staff, item, fields, branch_ids),
    do: put(staff, Category, item, fields, branch_ids, &Category.changeset/2, [])

  def put_product(staff, item, fields, branch_ids),
    do: put(staff, Product, item, fields, branch_ids, &Product.changeset/2, [:order])

  defp put(staff, schema, {item, locked}, fields, branch_ids, changeset_fun, extra) do
    type = schema |> Module.split() |> List.last()
    old = Map.fetch!(locked, schema)[item["id"]]
    scope = if type == "Category", do: "categories", else: "products"
    permission = if old, do: "#{scope}.update", else: "#{scope}.create"
    owners = if old, do: old.owner_snapshot, else: []

    allowed? =
      Repo.in_transaction?() and branch_ids != [] and
        Enum.all?(
          Enum.uniq(branch_ids ++ owners),
          &(Identity.authorize(staff, permission, &1) == :ok)
        ) and
        (is_nil(old) or owners != [] or Identity.can?(staff, "admin"))

    unless allowed?, do: throw({:snapshot_abort, :forbidden})

    attrs = Map.take(item, Enum.map(fields, &Atom.to_string/1))
    changeset = changeset_fun.(old || struct(schema, id: item["id"]), attrs)

    changeset =
      Enum.reduce(extra, changeset, fn field, acc ->
        Ecto.Changeset.put_change(acc, field, Map.get(attrs, Atom.to_string(field)))
      end)

    case Repo.insert_or_update(changeset) do
      {:ok, record} -> record
      {:error, reason} -> throw({:snapshot_abort, reason})
    end
  end
end
