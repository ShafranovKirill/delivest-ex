defmodule Delivest.RelationsDirectoryConstraintTest do
  use Delivest.DataCase, async: true
  alias Delivest.Relations.Ownership

  test "PostgreSQL allowed pair constraint matches catalog" do
    %{rows: [[expression]]} =
      Ecto.Adapters.SQL.query!(
        Delivest.Repo,
        """
          SELECT pg_get_constraintdef(oid)
          FROM pg_constraint
          WHERE conrelid = 'entity_relations'::regclass
            AND conname = 'entity_relations_catalog_pair_check'
        """,
        []
      )

    assert expression =~ "from_entity_type"
    assert expression =~ "'Branch'"
    assert expression =~ "to_entity_type"

    allowed =
      for pair <- Ownership.pairs(), do: pair.type |> Atom.to_string() |> String.capitalize()

    literals = Regex.scan(~r/'([^']+)'/, expression, capture: :all_but_first) |> List.flatten()
    assert Enum.sort(literals) == Enum.sort(["Branch" | allowed])
  end
end
