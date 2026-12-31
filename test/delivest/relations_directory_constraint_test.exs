defmodule Delivest.RelationsDirectoryConstraintTest do
  use Delivest.DataCase, async: true
  alias Delivest.Relations.{Links, Ownership}

  test "database pair constraint matches the registered directions exactly" do
    %{rows: [[expression]]} =
      Ecto.Adapters.SQL.query!(
        Delivest.Repo,
        """
          SELECT pg_get_expr(conbin, conrelid)
          FROM pg_constraint
          WHERE conrelid = 'entity_relations'::regclass
            AND conname = 'entity_relations_catalog_pair_check'
        """,
        []
      )

    names = ~w(Branch Product Category Stock Segment Client MarketingPolicy Other)

    %{rows: rows} =
      Ecto.Adapters.SQL.query!(
        Delivest.Repo,
        """
          SELECT f.from_entity_type, t.to_entity_type
          FROM unnest($1::varchar[]) AS f(from_entity_type)
          CROSS JOIN unnest($1::varchar[]) AS t(to_entity_type)
          WHERE #{expression}
        """,
        [names]
      )

    catalog =
      Enum.map(Ownership.pairs(), fn pair ->
        {"Branch", Macro.camelize(to_string(pair.type))}
      end)

    cross_module =
      Enum.map(Links.pairs(), fn {_, {source, target, _, _}} ->
        {Macro.camelize(to_string(source)), Macro.camelize(to_string(target))}
      end)

    assert Enum.sort(Enum.map(rows, &List.to_tuple/1)) == Enum.sort(catalog ++ cross_module)
  end
end
