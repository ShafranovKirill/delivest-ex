defmodule Delivest.Relations.OrderedLinks do
  @moduledoc false

  import Ecto.Query
  alias Delivest.Relations.{Directory, EntityRelation, Query}

  @key {:links, :popular_products}

  def popular_lock!(repo, branch_id) do
    true = repo.in_transaction?()
    {:ok, {:branch, id}} = Relix.Relations.reference(Directory, :branch, {:branch, branch_id})
    repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [id])
    id
  end

  def popular_add!(repo, product_id, branch_id, position),
    do: write!(repo, branch_id, :add, [product_id], position)

  def popular_put!(repo, product_id, branch_id, position),
    do: write!(repo, branch_id, :put, [product_id], position)

  def popular_remove!(repo, product_id, branch_id),
    do: write!(repo, branch_id, :remove, [product_id], 0)

  def popular_clear!(repo, branch_id), do: popular_replace!(repo, branch_id, [])

  def popular_replace!(repo, branch_id, product_ids),
    do: write!(repo, branch_id, :replace, product_ids, 0)

  def popular_reorder!(repo, branch_id, product_ids),
    do: write!(repo, branch_id, :reorder, product_ids, 0)

  def popular_reorder!(repo, product_id, branch_id, position),
    do: write!(repo, branch_id, :move, [product_id], position)

  def popular_query do
    from r in EntityRelation,
      where: r.from_entity_type == "Product" and r.to_entity_type == "Branch",
      select: %{
        id: r.id,
        product_id: type(r.from_id, :binary_id),
        branch_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def popular_reorder_entries!(repo, branch_id, ids, expected, check!) do
    branch_id = popular_lock!(repo, branch_id)
    {scope, scope_error} = check!.(branch_id)
    lock_reorder_branch!(repo, branch_id, scope, scope_error)

    rows =
      repo.all(
        from e in subquery(popular_query()),
          where: e.branch_id == ^branch_id,
          order_by: [asc: e.position, asc: e.inserted_at, asc: e.id]
      )

    if expected != :any and expected != Enum.map(rows, & &1.product_id),
      do: repo.rollback(:invalid_order)

    by_id = Map.new(rows, &{&1.product_id, &1})
    unless is_list(ids) and length(ids) == length(rows), do: repo.rollback(:invalid_order)
    desired = Map.new(Enum.with_index(ids))
    if map_size(desired) != length(ids), do: repo.rollback(:invalid_order)
    target_positions(repo, :reorder, desired, by_id)

    changes = Enum.reject(desired, fn {id, pos} -> by_id[id].position == pos end)
    {:ok, %{from: :product, to: :branch} = definition} = Relix.Relations.lookup(Directory, @key)

    Enum.each(changes, fn {id, position} ->
      prepare!(definition, branch_id, id, {:attach, {:replace, %{"position" => position}}})
    end)

    now = NaiveDateTime.utc_now(:second)
    changes |> Enum.chunk_every(1000) |> Enum.each(&update!(repo, branch_id, &1, now))

    entries =
      Enum.map(ids, fn id ->
        row = by_id[id]
        position = desired[id]
        if position == row.position, do: row, else: %{row | position: position, updated_at: now}
      end)

    {length(changes), entries}
  end

  # Lock only the live branch inside the subquery. The outer join distinguishes
  # an absent scope from a branch archived while the writer was waiting.
  defp lock_reorder_branch!(repo, branch_id, scope, scope_error) do
    locked =
      from b in "branches",
        where: b.id == type(^branch_id, :binary_id) and is_nil(b.deleted_at),
        select: %{id: type(b.id, :binary_id)},
        lock: "FOR NO KEY UPDATE"

    query =
      from m in subquery(scope),
        left_join: b in subquery(locked),
        on: b.id == m.branch_id,
        select: not is_nil(b.id)

    case repo.one(query) do
      nil -> repo.rollback(scope_error)
      false -> repo.rollback(:invalid_order)
      true -> :ok
    end
  end

  defp write!(repo, branch_id, action, ids, offset)
       when is_list(ids) and is_integer(offset) and offset >= 0 and
              offset + length(ids) <= 2_147_483_648 do
    branch_id = popular_lock!(repo, branch_id)
    {:ok, %{from: :product, to: :branch} = definition} = Relix.Relations.lookup(Directory, @key)
    error = error_for(action)
    products = product_ids!(repo, ids, error)
    desired = Map.new(Enum.with_index(products, offset))
    if map_size(desired) != length(products), do: repo.rollback(error)

    check_owners = action in [:add, :put, :replace] and products != []
    lock_and_validate!(repo, branch_id, products, check_owners, error)

    scope =
      from r in EntityRelation,
        where:
          r.from_entity_type == "Product" and r.to_entity_type == "Branch" and
            r.to_id == ^branch_id

    current = current_positions(repo, scope, products, action)
    target = target_positions(repo, action, desired, current)
    apply_diff!(repo, definition, branch_id, scope, current, target)
  end

  defp product_ids!(repo, ids, error) do
    Enum.map(ids, fn id ->
      case Relix.Relations.reference(Directory, :product, {:product, id}) do
        {:ok, {:product, uuid}} -> uuid
        _ -> repo.rollback(error)
      end
    end)
  end

  defp current_positions(repo, scope, products, action) do
    selected =
      if action in [:replace, :reorder],
        do: scope,
        else: where(scope, [r], r.from_id in ^products)

    repo.all(
      from r in selected,
        select: {r.from_id, type(fragment("(?->>'position')::integer", r.payload), :integer)}
    )
    |> Map.new()
  end

  defp target_positions(repo, :reorder, desired, current) do
    if map_size(current) != map_size(desired) or
         not Enum.all?(Map.keys(desired), &Map.has_key?(current, &1)),
       do: repo.rollback(:invalid_order)

    desired
  end

  defp target_positions(_, :remove, _, _), do: %{}
  defp target_positions(_, :add, desired, current), do: Map.merge(desired, current)
  defp target_positions(_, :move, _, current) when map_size(current) == 0, do: %{}
  defp target_positions(_, _, desired, _), do: desired

  defp apply_diff!(repo, definition, branch_id, scope, current, target) do
    deleted = Map.keys(Map.drop(current, Map.keys(target)))

    {inserted, updated} =
      target
      |> Enum.reject(fn {id, position} -> Map.get(current, id) == position end)
      |> Enum.split_with(fn {id, _} -> not Map.has_key?(current, id) end)

    Enum.each(deleted, &prepare!(definition, branch_id, &1, :detach))

    Enum.each(inserted ++ updated, fn {id, position} ->
      prepare!(definition, branch_id, id, {:attach, {:replace, %{"position" => position}}})
    end)

    now = NaiveDateTime.utc_now(:second)

    if deleted != [] do
      {_, actual} =
        repo.delete_all(from r in scope, where: r.from_id in ^deleted, select: r.from_id)

      if MapSet.new(actual) != MapSet.new(deleted), do: repo.rollback(:invalid_products)
    end

    inserted |> Enum.chunk_every(1000) |> Enum.each(&insert!(repo, branch_id, &1, now))
    updated |> Enum.chunk_every(1000) |> Enum.each(&update!(repo, branch_id, &1, now))
    {length(deleted) + length(inserted) + length(updated), nil}
  end

  defp error_for(:add), do: :product_not_found
  defp error_for(:reorder), do: :invalid_order
  defp error_for(_), do: :invalid_products

  # Match Ownership's product → branch order. A separate statement after both
  # locks sees ownership changes committed while either lock was pending.
  defp lock_and_validate!(repo, branch_id, products, check_owners, error) do
    if check_owners do
      locked =
        repo.query!(
          "SELECT id FROM products WHERE id = ANY($1::uuid[]) AND deleted_at IS NULL AND is_active = TRUE ORDER BY id FOR SHARE",
          [Enum.map(products, &Ecto.UUID.dump!/1)]
        )

      if locked.num_rows != length(products), do: repo.rollback(error)
    end

    branch =
      repo.query!(
        "SELECT id FROM branches WHERE id = $1 AND deleted_at IS NULL FOR NO KEY UPDATE",
        [Ecto.UUID.dump!(branch_id)]
      )

    if branch.num_rows != 1, do: repo.rollback(error)

    if check_owners do
      owned =
        Query.branch_membership_query("Product", branch_id)
        |> where([r], r.to_id in ^products)
        |> repo.all()

      if MapSet.new(owned) != MapSet.new(products), do: repo.rollback(error)
    end
  end

  defp prepare!(definition, branch_id, id, action) do
    {:ok, _} =
      Relix.Relations.Direct.prepare(definition, %{
        key: @key,
        from: {:product, id},
        to: {:branch, branch_id},
        action: action
      })
  end

  defp insert!(repo, branch_id, batch, now) do
    rows =
      Enum.map(batch, fn {id, position} ->
        %{
          id: Ecto.UUID.generate(),
          from_entity_type: "Product",
          from_id: id,
          to_entity_type: "Branch",
          to_id: branch_id,
          payload: %{"position" => position},
          inserted_at: now,
          updated_at: now
        }
      end)

    {count, actual} = repo.insert_all(EntityRelation, rows, returning: [:from_id, :payload])
    pairs = Map.new(actual, &{&1.from_id, &1.payload["position"]})
    if count != length(batch) or pairs != Map.new(batch), do: repo.rollback(:invalid_products)
  end

  defp update!(repo, branch_id, [{id, position}], now) do
    raw_id = Ecto.UUID.dump!(id)

    result =
      repo.query!(
        """
        UPDATE entity_relations AS r
        SET payload = jsonb_build_object('position', $2::integer), updated_at = $4
        WHERE r.from_entity_type = 'Product' AND r.to_entity_type = 'Branch'
          AND r.to_id = $3 AND r.from_id = $1
        RETURNING r.from_id, (r.payload->>'position')::integer
        """,
        [raw_id, position, Ecto.UUID.dump!(branch_id), now]
      )

    if result.num_rows != 1 or result.rows != [[raw_id, position]],
      do: repo.rollback(:invalid_order)
  end

  defp update!(repo, branch_id, batch, now) do
    {ids, positions} = Enum.unzip(batch)
    raw_ids = Enum.map(ids, &Ecto.UUID.dump!/1)

    result =
      repo.query!(
        """
        UPDATE entity_relations AS r
        SET payload = jsonb_build_object('position', v.pos), updated_at = $4
        FROM unnest($1::uuid[], $2::integer[]) AS v(product_id, pos)
        WHERE r.from_entity_type = 'Product' AND r.to_entity_type = 'Branch'
          AND r.to_id = $3 AND r.from_id = v.product_id
        RETURNING r.from_id, (r.payload->>'position')::integer
        """,
        [raw_ids, positions, Ecto.UUID.dump!(branch_id), now]
      )

    actual = Map.new(result.rows, fn [id, position] -> {id, position} end)

    if result.num_rows != length(batch) or actual != Map.new(Enum.zip(raw_ids, positions)),
      do: repo.rollback(:invalid_order)
  end
end
