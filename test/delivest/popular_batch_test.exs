defmodule Delivest.PopularBatchTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Net.Product
  alias Delivest.Popular
  alias Delivest.Relations.EntityRelation

  setup do
    branch = insert(:branch)
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    {:ok, _} = Popular.update_settings(admin, branch.id, %{mode: :manual})
    %{branch: branch, admin: admin}
  end

  for count <- [1, 100, 1000] do
    test "reorder and replace batch #{count} positions and skip identical writes", %{
      branch: branch,
      admin: admin
    } do
      ids = products(branch.id, unquote(count))
      assert {:ok, _} = Popular.replace_products(admin, branch.id, ids)
      reverse = Enum.reverse(ids)

      for {action, command, order} <- [
            {:reorder, &Popular.reorder/3, reverse},
            {:replace, &Popular.replace_products/3, ids}
          ] do
        # A single product can still need renumbering after a previous removal.
        if length(order) == 1 do
          Repo.update_all(
            from(r in EntityRelation,
              where: r.to_id == ^branch.id and r.from_entity_type == "Product"
            ),
            set: [payload: %{"position" => 1}]
          )
        end

        write = fn -> command.(admin, branch.id, order) end
        {result, trace} = capture_write(write)
        assert_writes(trace, action, ["UPDATE"])
        entries = Popular.list_entries(branch.id)
        assert Enum.map(entries, &{&1.product_id, &1.position}) == Enum.with_index(order)
        if action == :reorder, do: assert(result == entries)
        {repeat, trace} = capture_write(write)
        assert_writes(trace, action, [])
        if action == :reorder, do: assert(repeat == entries)
        assert Popular.list_entries(branch.id) == entries
      end
    end
  end

  test "reorder distinguishes missing manual settings from an archived manual branch", %{
    branch: branch,
    admin: admin
  } do
    unconfigured = insert(:branch)
    assert {:error, :invalid_mode} = Popular.reorder(admin, Ecto.UUID.generate(), [])
    assert {:error, :invalid_mode} = Popular.reorder(admin, unconfigured.id, [])

    Repo.update!(Ecto.Changeset.change(branch, deleted_at: DateTime.utc_now(:second)))
    assert {:error, :invalid_order} = Popular.reorder(admin, branch.id, [])
  end

  test "reorder uses live branch grants and preserves unchanged entries", %{
    branch: branch,
    admin: admin
  } do
    [a, b, c] = products(branch.id, 3)
    {:ok, _} = Popular.replace_products(admin, branch.id, [a, b, c])
    old = ~N[2020-01-01 00:00:00]

    {3, _} =
      Repo.update_all(
        from(r in EntityRelation,
          where: r.to_id == ^branch.id and r.from_entity_type == "Product"
        ),
        set: [inserted_at: old, updated_at: old]
      )

    [fixed, left, right] = Popular.list_entries(branch.id)

    role = insert(:role, permissions: ["products.update"])
    editor = insert(:staff, role: role)
    insert(:staff_branch, staff: editor, branch: branch)
    other = insert(:branch)
    assert {:error, :forbidden} = Popular.reorder(editor, other.id, [])

    assert {:ok, [^fixed, moved_right, moved_left] = entries} =
             Popular.reorder(editor.id, branch.id, [a, c, b], [a, b, c])

    assert entries == Popular.list_entries(branch.id)

    for {before, moved} <- [{left, moved_left}, {right, moved_right}] do
      assert moved.id == before.id
      assert moved.inserted_at == before.inserted_at
      assert DateTime.after?(moved.updated_at, before.updated_at)
    end

    editor = Repo.preload(editor, [:role, :branches])
    Repo.update!(Ecto.Changeset.change(role, permissions: []))
    assert {:error, :forbidden} = Popular.reorder(editor, branch.id, [a, b, c])
    Repo.update!(Ecto.Changeset.change(admin, deleted_at: DateTime.utc_now(:second)))
    assert {:error, :forbidden} = Popular.reorder(admin, branch.id, [a, b, c])
    assert Popular.list_entries(branch.id) == entries
  end

  test "replacement keeps the identity and creation time of survivors and only dates moves", %{
    branch: branch,
    admin: admin
  } do
    [a, b, c, d] = products(branch.id, 4)
    {:ok, _} = Popular.replace_products(admin, branch.id, [a, b, c])
    old = ~N[2020-01-01 00:00:00]

    {3, _} =
      Repo.update_all(
        from(r in EntityRelation,
          where: r.to_id == ^branch.id and r.from_entity_type == "Product"
        ),
        set: [inserted_at: old, updated_at: old]
      )

    [fixed, removed, moved] = Popular.list_entries(branch.id)
    assert {:ok, _} = Popular.replace_products(admin, branch.id, [a, c, d])
    assert [^fixed, next, added] = Popular.list_entries(branch.id)
    assert next.id == moved.id
    assert next.product_id == c
    assert next.position == 1
    assert next.inserted_at == moved.inserted_at
    assert DateTime.after?(next.updated_at, moved.updated_at)
    assert added.product_id == d
    assert added.id != removed.id
    refute Repo.get(EntityRelation, removed.id)
  end

  test "a same-length substitution and a read-only editor leave the order intact", %{
    branch: branch,
    admin: admin
  } do
    [a, b, c] = products(branch.id, 3)
    reader = insert(:staff, role: insert(:role, permissions: ["products.read"]))
    {:ok, _} = Popular.replace_products(admin, branch.id, [a, b])
    before = Popular.list_entries(branch.id)

    for expected <- [:any, [a, b]], invalid <- [[a, c], [a, a], [a, "invalid"]] do
      assert {:error, :invalid_order} = Popular.reorder(admin, branch.id, invalid, expected)
    end

    assert {:error, :invalid_order} = Popular.reorder(admin, branch.id, [b, a], [a, "invalid"])
    assert {:error, :forbidden} = Popular.reorder(reader, branch.id, [b, a])
    assert {:error, :forbidden} = Popular.replace_products(reader, branch.id, [c])
    assert Popular.list_entries(branch.id) == before
  end

  test "an inactive owned product cannot be added or replace a selection", %{
    branch: branch,
    admin: admin
  } do
    product = insert_branch_product(branch.id, is_active: false)
    assert {:error, :product_not_found} = Popular.add_product(admin, branch.id, product.id)
    assert {:error, :invalid_products} = Popular.replace_products(admin, branch.id, [product.id])
    assert Popular.list_product_ids(branch.id) == []
  end

  defp products(branch_id, count) do
    now = DateTime.utc_now(:second)

    rows =
      for i <- 1..count,
          do: %{
            id: Ecto.UUID.generate(),
            name: "Batch #{i}",
            price: 100,
            is_active: true,
            inserted_at: now,
            updated_at: now
          }

    {^count, _} = Repo.insert_all(Product, rows)
    ids = Enum.map(rows, & &1.id)
    stamp = DateTime.to_naive(now)

    owners =
      for id <- ids,
          do: %{
            id: Ecto.UUID.generate(),
            from_entity_type: "Branch",
            from_id: branch_id,
            to_entity_type: "Product",
            to_id: id,
            payload: %{},
            inserted_at: stamp,
            updated_at: stamp
          }

    {^count, _} = Repo.insert_all(EntityRelation, owners)
    ids
  end

  defp assert_writes(trace, action, expected) do
    assert Enum.filter(trace, &is_binary/1) == expected

    if action == :reorder do
      assert Enum.filter(trace, &is_atom/1) == [:lock, :authorize, :selection, :authorize]
    end
  end

  defp capture_write(write) do
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:delivest, :repo, :query], &__MODULE__.capture/4, {self(), ref})

    try do
      assert {:ok, result} = write.()
      {result, collect(ref)}
    after
      :telemetry.detach(ref)
    end
  end

  def capture(_, _, %{query: query}, {pid, ref}) when pid == self() do
    case Regex.run(~r/\b(UPDATE|DELETE FROM|INSERT INTO)\s+"?entity_relations"?\b/i, query) do
      [_, operation] ->
        send(pid, {ref, String.upcase(operation)})

      nil ->
        cond do
          query =~ "pg_advisory_xact_lock(hashtext($1))" ->
            send(pid, {ref, :lock})

          query =~ ~s(FROM "staff") and query =~ ~s(JOIN "staff_branches") and
              query =~ ~s(JOIN "roles") ->
            send(pid, {ref, :authorize})

          query =~ ~s(FROM "entity_relations") and query =~ "position" ->
            send(pid, {ref, :selection})

          true ->
            :ok
        end
    end
  end

  def capture(_, _, _, _), do: :ok

  defp collect(ref) do
    receive do
      {^ref, op} -> [op | collect(ref)]
    after
      0 -> []
    end
  end
end
