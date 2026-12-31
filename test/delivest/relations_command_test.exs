defmodule Delivest.RelationsCommandTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory
  alias Delivest.Relations
  alias Delivest.Relations.{Context, EntityRelation}

  defmodule TamperingRepo do
    alias Delivest.Repo
    defdelegate all(query), to: Repo
    defdelegate one(query), to: Repo
    defdelegate exists?(query), to: Repo
    defdelegate preload(struct, associations), to: Repo
    defdelegate in_transaction?(), to: Repo
    defdelegate in_multi?(), to: Repo
    defdelegate transaction(fun), to: Repo
    defdelegate transact(fun), to: Repo
    defdelegate rollback(reason), to: Repo

    def insert(changeset, opts), do: Repo.insert(changeset, opts) |> tamper(:insert)
    def update(changeset), do: Repo.update(changeset) |> tamper(:update)
    def update(changeset, opts), do: Repo.update(changeset, opts) |> tamper(:update)
    def delete(row), do: Repo.delete(row) |> tamper(:delete)
    def delete_all(query), do: delete_all(query, [])

    def delete_all(query, opts) do
      case Repo.delete_all(query, opts) do
        {1, [row]} ->
          case Process.get(:relation_evidence_tamper) do
            {:delete, field, value} -> {1, [Map.put(row, field, value)]}
            _ -> {1, [row]}
          end

        result ->
          result
      end
    end

    defp tamper({:ok, row}, operation) do
      case Process.get(:relation_evidence_tamper) do
        {^operation, field, value} -> {:ok, Map.put(row, field, value)}
        _ -> {:ok, row}
      end
    end

    defp tamper(other, _), do: other
  end

  setup do
    %{
      branch: insert(:branch),
      product: insert(:product),
      staff: insert(:staff, role: insert(:role, permissions: ["admin"]))
    }
  end

  test "editor command rejects forged scope and reverse direction", fixture do
    %{branch: branch, product: product, staff: staff} = fixture
    other = insert(:branch)
    context = Context.editor(Repo, staff, branch.id)

    assert {:error, _} =
             Relations.command(context, intent(other.id, product.id, {:attach, :preserve}))

    assert {:error, _} =
             Relations.command(context, %{
               key: :product_owners,
               from: product.id,
               to: branch.id,
               action: {:attach, :preserve}
             })

    refute Relations.related?("Branch", branch.id, "Product", product.id)
    refute Relations.related?("Branch", other.id, "Product", product.id)
  end

  test "service actor cannot issue an editor command and an orphan requires admin", fixture do
    %{branch: branch, product: product, staff: admin} = fixture
    command = intent(branch.id, product.id, {:attach, :preserve})
    staff = insert(:staff, role: insert(:role, permissions: ["products.update"]))
    insert(:staff_branch, staff: staff, branch: branch)

    assert {:error, _} = Relations.command(Context.service(Repo), command)
    assert {:error, _} = Relations.command(Context.editor(Repo, staff, branch.id), command)
    assert {:ok, _} = Relations.command(Context.editor(Repo, admin, branch.id), command)
  end

  test "creator context cannot attach an existing orphan with a forged proof", fixture do
    %{branch: branch, product: product, staff: staff} = fixture

    assert {:error, :forbidden} =
             Relations.command(
               Context.creator(Repo, staff, branch.id, product.id, make_ref()),
               intent(branch.id, product.id, {:attach, :preserve})
             )

    refute Relations.related?("Branch", branch.id, "Product", product.id)
  end

  test "Direct rejects a forged status before the surrounding transaction commits", fixture do
    %{branch: branch, product: product} = fixture

    {:ok, definition} =
      Relix.Relations.lookup(Delivest.Relations.Directory, {:ownership, :branch_products})

    {:ok, intent} =
      Relix.Relations.Direct.prepare(definition, %{
        key: {:ownership, :branch_products},
        from: {:branch, branch.id},
        to: {:product, product.id},
        action: {:attach, :preserve}
      })

    assert {:error, :invalid_reply} =
             Repo.transaction(fn ->
               {:ok, plan} = Relix.Relations.Direct.plan(intent, :absent)

               evidence = %{
                 from: intent.from,
                 to: intent.to,
                 status: :updated,
                 relation: %{
                   id: Ecto.UUID.generate(),
                   from: intent.from,
                   to: intent.to,
                   metadata: %{}
                 }
               }

               case Relix.Relations.Direct.verify(intent, plan, evidence) do
                 {:error, reason} -> Repo.rollback(reason)
                 success -> success
               end
             end)
  end

  test "replay preserves the entire row without pending revisions", fixture do
    %{branch: branch, product: product, staff: staff} = fixture
    context = Context.editor(Repo, staff, branch.id)
    payload = %{"source" => "import", "nested" => [%{"value" => true}]}

    assert {:ok, row} =
             Relations.command(
               context,
               intent(branch.id, product.id, {:attach, {:replace, payload}})
             )

    before = revisions()

    assert {:ok, ^row} =
             Relations.command(context, intent(branch.id, product.id, {:attach, :preserve}))

    assert Repo.get!(EntityRelation, row.id) == row
    assert revisions() == before
  end

  test "forged insert evidence rolls back an earlier write and the pair", fixture do
    %{branch: branch, product: product, staff: staff} = fixture

    for {field, value} <- [
          id: Ecto.UUID.generate(),
          from_id: Ecto.UUID.generate(),
          to_id: Ecto.UUID.generate(),
          payload: %{"forged" => true},
          inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.add(-60)
        ] do
      extra_id = Ecto.UUID.generate()
      Process.put(:relation_evidence_tamper, {:insert, field, value})

      assert {:error, _} =
               Repo.transaction(fn ->
                 insert(:product, id: extra_id)

                 Relations.command(
                   Context.editor(TamperingRepo, staff, branch.id),
                   intent(branch.id, product.id, {:attach, :preserve})
                 )
               end)

      refute Repo.get(Delivest.Net.Product, extra_id)
      refute Relations.related?("Branch", branch.id, "Product", product.id)
    end

    Process.delete(:relation_evidence_tamper)
  end

  test "forged confirmation in Multi.run rolls back the preceding insert", fixture do
    %{branch: branch, product: product, staff: staff} = fixture
    extra_id = Ecto.UUID.generate()
    Process.put(:relation_evidence_tamper, {:insert, :to_id, Ecto.UUID.generate()})

    multi =
      Ecto.Multi.new()
      |> Ecto.Multi.insert(:preceding, build(:product, id: extra_id))
      |> Ecto.Multi.run(:edge, fn _repo, _changes ->
        Relations.command(
          Context.editor(TamperingRepo, staff, branch.id),
          intent(branch.id, product.id, {:attach, :preserve})
        )
      end)

    assert {:error, :edge, _, _} = Repo.transaction(multi)
    refute Repo.get(Delivest.Net.Product, extra_id)
    refute Relations.related?("Branch", branch.id, "Product", product.id)
    Process.delete(:relation_evidence_tamper)
  end

  test "forged update and deletion evidence roll back the stored pair", fixture do
    %{branch: branch, product: product, staff: staff} = fixture

    assert {:ok, row} =
             Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id, %{
               "keep" => true
             })

    context = Context.editor(TamperingRepo, staff, branch.id)

    for {field, value} <- [
          id: Ecto.UUID.generate(),
          from_id: Ecto.UUID.generate(),
          to_id: Ecto.UUID.generate(),
          payload: %{"forged" => true},
          inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.add(-60)
        ] do
      Process.put(:relation_evidence_tamper, {:update, field, value})

      assert {:error, _} =
               Relations.command(
                 context,
                 intent(branch.id, product.id, {:attach, {:replace, %{"new" => true}}})
               )

      assert Repo.get!(EntityRelation, row.id) == row
    end

    Process.put(:relation_evidence_tamper, {:delete, :id, Ecto.UUID.generate()})
    assert {:error, _} = Relations.command(context, intent(branch.id, product.id, :detach))
    assert Repo.get!(EntityRelation, row.id) == row
    Process.delete(:relation_evidence_tamper)
  end

  test "permission changes and the last of 101 owners are checked at command time", fixture do
    %{product: product} = fixture
    branches = for _ <- 1..101, do: insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.update"]))

    for branch <- branches do
      assert {:ok, _} =
               Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    end

    for branch <- Enum.take(branches, 100),
        do: insert(:staff_branch, staff: staff, branch: branch)

    first = hd(branches)
    context = Context.editor(Repo, staff, first.id)
    command = intent(first.id, product.id, {:attach, {:replace, %{"edited" => true}}})

    assert {:error, _} = Relations.command(context, command)
    assert Repo.get_by!(EntityRelation, from_id: first.id, to_id: product.id).payload == %{}

    last = List.last(branches)
    grant = insert(:staff_branch, staff: staff, branch: last)
    assert {:ok, _} = Relations.command(context, command)

    Repo.delete!(grant)

    assert {:error, _} =
             Relations.command(
               context,
               intent(first.id, product.id, {:attach, {:replace, %{"edited" => false}}})
             )
  end

  test "a newly added owner invalidates the prior editor authority", fixture do
    %{branch: branch, product: product} = fixture
    staff = insert(:staff, role: insert(:role, permissions: ["products.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    context = Context.editor(Repo, staff, branch.id)
    command = intent(branch.id, product.id, {:attach, {:replace, %{"new" => true}}})

    other = insert(:branch)
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", other.id, "Product", product.id)
    assert {:error, _} = Relations.command(context, command)
    assert Repo.get_by!(EntityRelation, from_id: branch.id, to_id: product.id).payload == %{}
  end

  defp intent(branch_id, product_id, action),
    do: %{key: :branch_products, from: branch_id, to: product_id, action: action}

  defp revisions do
    result =
      Repo.query!("""
      SELECT section, scope, delta FROM storefront_revision_pending
      WHERE transaction_id = pg_current_xact_id() AND section IN ('menu', 'stories')
      """)

    Map.new(result.rows, fn [section, scope, delta] -> {{section, scope}, delta} end)
  end
end
