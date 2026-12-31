defmodule Delivest.RelationsTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Relations
  alias Delivest.Relations.EntityRelation

  defmodule TrackingRepo do
    alias Delivest.Repo

    defdelegate in_transaction?(), to: Repo
    defdelegate transact(fun), to: Repo
    defdelegate one(query), to: Repo

    for operation <- [:all, :exists?, :delete_all] do
      def unquote(operation)(query) do
        send(self(), {:repo, unquote(operation)})
        apply(Repo, unquote(operation), [query])
      end
    end
  end

  setup do
    %{branch: insert(:branch), product: insert(:product)}
  end

  test "lookup is directional and detaching one owner preserves the other", %{
    branch: a,
    product: p
  } do
    b = insert(:branch)

    for branch <- [a, b] do
      assert {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", p.id)
    end

    assert Relations.related?("Branch", a.id, "Product", p.id)
    assert Relations.list_target_ids("Branch", a.id, "Product") == [p.id]

    assert Enum.sort(Relations.list_source_ids("Product", p.id, "Branch")) ==
             Enum.sort([a.id, b.id])

    assert {1, nil} = Relations.delete_relation(Repo, "Branch", a.id, "Product", p.id)
    after_delete = revisions()
    assert {0, nil} = Relations.delete_relation("Branch", a.id, "Product", p.id)
    assert revisions() == after_delete
    refute Relations.related?(Repo, "Branch", a.id, "Product", p.id)
    assert Relations.list_source_ids(Repo, "Product", p.id, "Branch") == [b.id]
    assert Relations.list_target_ids(Repo, "Branch", b.id, "Product") == [p.id]
  end

  test "read and delete helpers honor the supplied repo", %{branch: b, product: p} do
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Product", p.id)
    assert Relations.related?(TrackingRepo, "Branch", b.id, "Product", p.id)
    assert_received {:repo, :exists?}
    assert Relations.list_target_ids(TrackingRepo, "Branch", b.id, "Product") == [p.id]
    assert_received {:repo, :all}
    assert Relations.list_source_ids(TrackingRepo, "Product", p.id, "Branch") == [b.id]
    assert_received {:repo, :all}
    assert {1, nil} = Relations.delete_relation(TrackingRepo, "Branch", b.id, "Product", p.id)
    assert_received {:repo, :delete_all}
  end

  test "reversed, unknown, malformed and missing endpoints fail without writes", %{
    branch: b,
    product: p
  } do
    before = revisions()

    for {source, from_id, target, to_id} <- [
          {"Product", p.id, "Branch", b.id},
          {"Other", b.id, "Product", p.id},
          {"Branch", b.id, "Unknown", p.id},
          {"Branch", nil, "Product", p.id},
          {"Branch", Ecto.UUID.dump!(b.id), "Product", p.id},
          {"Branch", b.id, "Product", "invalid"},
          {"Branch", Ecto.UUID.generate(), "Product", p.id},
          {"Branch", b.id, "Product", Ecto.UUID.generate()}
        ] do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Relations.create_relation(Repo, source, from_id, target, to_id)

      refute Relations.related?(source, from_id, target, to_id)
    end

    assert [] = Relations.list_source_ids("Product", "invalid", "Branch")
    assert [] = Relations.list_target_ids("Unknown", b.id, "Product")
    assert {0, nil} = Relations.delete_relation("Branch", b.id, "Product", nil)
    assert revisions() == before
  end

  test "archived endpoints retain ownership but cannot receive new links", %{
    branch: b,
    product: p
  } do
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Product", p.id)

    for entity <- [b, p] do
      entity |> change(deleted_at: DateTime.utc_now(:second)) |> Repo.update!()
    end

    assert Relations.related?("Branch", b.id, "Product", p.id)

    assert {:error, %Ecto.Changeset{}} =
             Relations.create_relation(Repo, "Branch", insert(:branch).id, "Product", p.id)

    assert {:error, %Ecto.Changeset{}} =
             Relations.create_relation(Repo, "Branch", b.id, "Product", insert(:product).id)

    assert Relations.list_source_ids("Product", p.id, "Branch") == [b.id]
    assert Relations.list_target_ids("Branch", b.id, "Product") == [p.id]
  end

  test "reattaching preserves the persisted row and emits no menu or stories revisions", %{
    branch: b,
    product: p
  } do
    payload = %{"details" => [nil, true, 1, %{"key" => "value"}]}
    before = revisions()
    assert {:ok, row} = Relations.create_relation(Repo, "Branch", b.id, "Product", p.id, payload)
    after_insert = revisions()

    for key <- [{"menu", b.id}, {"stories", "*"}] do
      assert Map.fetch!(after_insert, key) == Map.get(before, key, 0) + 1
    end

    stored = Repo.get!(EntityRelation, row.id)
    assert stored.payload == payload
    assert {:ok, ^stored} = Relations.create_relation(Repo, "Branch", b.id, "Product", p.id)

    assert {:ok, ^stored} =
             Relations.create_relation(Repo, "Branch", b.id, "Product", p.id, payload)

    assert revisions() == after_insert

    for replacement <- [%{"new" => 2}, %{}] do
      assert {:ok, updated} =
               Relations.create_relation(Repo, "Branch", b.id, "Product", p.id, replacement)

      assert updated.id == stored.id
      assert updated.inserted_at == stored.inserted_at
      assert updated.payload == replacement
      assert updated == Repo.get!(EntityRelation, stored.id)
    end
  end

  test "invalid metadata cannot overwrite a stored object", %{branch: b, product: p} do
    assert {:ok, row} =
             Relations.create_relation(Repo, "Branch", b.id, "Product", p.id, %{"keep" => true})

    before = revisions()

    for invalid <- [
          nil,
          [],
          1,
          "{}",
          %{atom: 1},
          %{"nested" => [%{bad: true}]},
          %{"bad" => self()}
        ] do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Relations.create_relation(Repo, "Branch", b.id, "Product", p.id, invalid)
    end

    assert Repo.get!(EntityRelation, row.id).payload == %{"keep" => true}
    assert revisions() == before
  end

  test "an outer rollback undoes attach, detach and pending revisions", %{branch: b, product: p} do
    category = insert(:category)
    assert {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Category", category.id)
    before = revisions()

    assert {:error, :cancel} =
             Repo.transaction(fn ->
               assert {1, nil} =
                        Relations.delete_relation(Repo, "Branch", b.id, "Category", category.id)

               assert {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Product", p.id)
               assert Relations.related?(Repo, "Branch", b.id, "Product", p.id)
               Repo.rollback(:cancel)
             end)

    assert Relations.related?("Branch", b.id, "Category", category.id)
    refute Relations.related?("Branch", b.id, "Product", p.id)
    assert revisions() == before
  end

  defp revisions do
    result =
      Repo.query!("""
      SELECT section, scope, delta FROM storefront_revision_pending
      WHERE transaction_id = pg_current_xact_id() AND section IN ('menu', 'stories')
      """)

    Map.new(result.rows, fn [section, scope, delta] -> {{section, scope}, delta} end)
  end
end
