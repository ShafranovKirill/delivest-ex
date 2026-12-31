defmodule Delivest.RelationsLinksTest do
  use Delivest.DataCase, async: true
  import Delivest.Factory
  alias Delivest.Relations.{Context, Directory, Links}

  test "registered links expose typed read and write operations" do
    assert :ok =
             Relix.Relations.Registry.check!(Directory, [
               Directory,
               Delivest.Relations.Ownership,
               Links
             ])

    for {key, {source, target, source_column, target_column}} <- Links.pairs() do
      assert {:ok, definition} = Relix.Relations.lookup(Directory, {:links, key})
      assert definition.from == source and definition.to == target
      assert {:ok, _} = Relix.Relations.operation(definition, :grouped)
      assert {:ok, _} = Relix.Relations.operation(definition, :attach)
      assert Links.sql(key) =~ "from_id AS #{source_column}"
      assert Links.sql(key) =~ "to_id AS #{target_column}"
      assert %Ecto.Query{} = Links.query(key)
    end
  end

  test "service context cannot command writes" do
    id = Ecto.UUID.generate()

    input = %{
      key: {:links, :segment_branches},
      from: {:segment, id},
      to: {:branch, id},
      action: {:attach, :preserve}
    }

    assert {:error, :forbidden} = Links.command(Context.service(Delivest.Repo), input)
    assert {:error, :forbidden} = Links.command(%{}, %{})
    assert {:error, :forbidden} = Links.read(%{}, %{})
    assert {:error, :forbidden} = Links.load_set(%{}, %{})
  end

  test "directory reads a typed segment to branch relation" do
    branch = insert(:branch)

    segment =
      Delivest.Repo.insert!(%Delivest.Segments.Segment{
        name: "Manual",
        kind: :manual,
        scope: :branches
      })

    Delivest.Repo.insert!(
      Delivest.Relations.EntityRelation.changeset(
        %Delivest.Relations.EntityRelation{},
        %{
          from_entity_type: "Segment",
          from_id: segment.id,
          to_entity_type: "Branch",
          to_id: branch.id,
          payload: %{}
        }
      )
    )

    assert {:ok, %{value: true}} =
             Directory.exists?(
               Context.service(Delivest.Repo),
               %{key: {:links, :segment_branches}, scope: :installation},
               {:segment, segment.id},
               {:branch, branch.id}
             )
  end
end
