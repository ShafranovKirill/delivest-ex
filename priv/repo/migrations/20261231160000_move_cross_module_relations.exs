defmodule Delivest.Repo.Migrations.MoveCrossModuleRelations do
  use Ecto.Migration

  @pairs [
    {"segment_branches", "Segment", "segment_id", "Branch", "branch_id", false},
    {"segment_manual_members", "Segment", "segment_id", "Client", "client_id", true},
    {"marketing_policy_branches", "MarketingPolicy", "policy_id", "Branch", "branch_id", false},
    {"marketing_policy_excluded_clients", "MarketingPolicy", "policy_id", "Client", "client_id",
     false},
    {"marketing_policy_excluded_segments", "MarketingPolicy", "policy_id", "Segment",
     "segment_id", false},
    {"popular_products", "Product", "product_id", "Branch", "branch_id", true}
  ]

  def up do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("SET LOCAL statement_timeout = '120s'")

    for table <-
          ~w(segments marketing_policies products branches clients entity_relations) ++
            Enum.map(@pairs, &elem(&1, 0)) do
      execute("LOCK TABLE #{table} IN SHARE ROW EXCLUSIVE MODE")
    end

    execute("ALTER TABLE entity_relations DROP CONSTRAINT entity_relations_branch_fkey")
    execute("ALTER TABLE entity_relations DROP CONSTRAINT entity_relations_catalog_pair_check")

    execute("""
    ALTER TABLE entity_relations ADD CONSTRAINT entity_relations_catalog_pair_check CHECK (
      (from_entity_type = 'Branch' AND to_entity_type IN ('Product','Category','Stock')) OR
      (from_entity_type = 'Segment' AND to_entity_type IN ('Branch','Client')) OR
      (from_entity_type = 'MarketingPolicy' AND to_entity_type IN ('Branch','Client','Segment')) OR
      (from_entity_type = 'Product' AND to_entity_type = 'Branch'))
    """)

    execute("""
    ALTER TABLE entity_relations
      ADD COLUMN source_branch_id uuid GENERATED ALWAYS AS (CASE WHEN from_entity_type = 'Branch' THEN from_id END) STORED,
      ADD COLUMN source_segment_id uuid GENERATED ALWAYS AS (CASE WHEN from_entity_type = 'Segment' THEN from_id END) STORED,
      ADD COLUMN source_policy_id uuid GENERATED ALWAYS AS (CASE WHEN from_entity_type = 'MarketingPolicy' THEN from_id END) STORED,
      ADD COLUMN source_product_id uuid GENERATED ALWAYS AS (CASE WHEN from_entity_type = 'Product' THEN from_id END) STORED,
      ADD COLUMN target_branch_cascade_id uuid GENERATED ALWAYS AS (CASE WHEN to_entity_type = 'Branch' AND from_entity_type IN ('Segment','Product') THEN to_id END) STORED,
      ADD COLUMN target_branch_restrict_id uuid GENERATED ALWAYS AS (CASE WHEN to_entity_type = 'Branch' AND from_entity_type = 'MarketingPolicy' THEN to_id END) STORED,
      ADD COLUMN target_client_cascade_id uuid GENERATED ALWAYS AS (CASE WHEN to_entity_type = 'Client' AND from_entity_type = 'Segment' THEN to_id END) STORED,
      ADD COLUMN target_client_restrict_id uuid GENERATED ALWAYS AS (CASE WHEN to_entity_type = 'Client' AND from_entity_type = 'MarketingPolicy' THEN to_id END) STORED,
      ADD COLUMN target_segment_restrict_id uuid GENERATED ALWAYS AS (CASE WHEN to_entity_type = 'Segment' THEN to_id END) STORED
    """)

    for {column, table, action} <- [
          {"source_branch_id", "branches", "CASCADE"},
          {"source_segment_id", "segments", "CASCADE"},
          {"source_policy_id", "marketing_policies", "CASCADE"},
          {"source_product_id", "products", "CASCADE"},
          {"target_branch_cascade_id", "branches", "CASCADE"},
          {"target_branch_restrict_id", "branches", "NO ACTION"},
          {"target_client_cascade_id", "clients", "CASCADE"},
          {"target_client_restrict_id", "clients", "NO ACTION"},
          {"target_segment_restrict_id", "segments", "NO ACTION"}
        ] do
      constraint =
        if column == "source_branch_id",
          do: "entity_relations_branch_fkey",
          else: "entity_relations_#{column}_fkey"

      execute(
        "ALTER TABLE entity_relations ADD CONSTRAINT #{constraint} FOREIGN KEY (#{column}) REFERENCES #{table}(id) ON DELETE #{action}"
      )

      execute(
        "CREATE INDEX entity_relations_#{column}_index ON entity_relations (#{column}) WHERE #{column} IS NOT NULL"
      )
    end

    execute("""
    ALTER TABLE entity_relations ADD CONSTRAINT entity_relations_cross_module_payload_check CHECK (
      from_entity_type = 'Branch' OR
      (from_entity_type IN ('Segment','MarketingPolicy') AND payload = '{}'::jsonb) OR
      (from_entity_type = 'Product' AND to_entity_type = 'Branch'
        AND jsonb_typeof(payload->'position') = 'number'
        AND payload = jsonb_build_object('position', payload->'position')
        AND (payload->>'position') ~ '^-?[0-9]+$'
        AND (payload->>'position')::numeric BETWEEN -2147483648 AND 2147483647)
    )
    """)

    execute(
      "CREATE INDEX entity_relations_popular_position_index ON entity_relations (to_id, ((payload->>'position')::integer)) WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch'"
    )

    execute("DROP TRIGGER storefront_global_revision ON entity_relations")

    execute("""
    CREATE FUNCTION storefront_relation_revision() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE has_catalog boolean := false; has_popular boolean := false;
    BEGIN
      IF TG_OP = 'INSERT' THEN
        SELECT EXISTS(SELECT 1 FROM new_rows WHERE from_entity_type = 'Branch'),
               EXISTS(SELECT 1 FROM new_rows WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch')
          INTO has_catalog, has_popular;
      ELSIF TG_OP = 'DELETE' THEN
        SELECT EXISTS(SELECT 1 FROM old_rows WHERE from_entity_type = 'Branch'),
               EXISTS(SELECT 1 FROM old_rows WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch')
          INTO has_catalog, has_popular;
      ELSE
        SELECT EXISTS(SELECT 1 FROM (SELECT from_entity_type,to_entity_type FROM old_rows UNION ALL SELECT from_entity_type,to_entity_type FROM new_rows) changed WHERE from_entity_type = 'Branch'),
               EXISTS(SELECT 1 FROM (SELECT from_entity_type,to_entity_type FROM old_rows UNION ALL SELECT from_entity_type,to_entity_type FROM new_rows) changed WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch')
          INTO has_catalog, has_popular;
      END IF;
      IF has_catalog THEN PERFORM storefront_record_revision('stories', '*'); END IF;
      IF has_popular THEN PERFORM storefront_record_revision('menu', '*'); END IF;
      RETURN NULL;
    END; $$
    """)

    execute(
      "CREATE TRIGGER storefront_relation_revision_insert AFTER INSERT ON entity_relations REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION storefront_relation_revision()"
    )

    execute(
      "CREATE TRIGGER storefront_relation_revision_update AFTER UPDATE ON entity_relations REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION storefront_relation_revision()"
    )

    execute(
      "CREATE TRIGGER storefront_relation_revision_delete AFTER DELETE ON entity_relations REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION storefront_relation_revision()"
    )

    execute(
      "CREATE TRIGGER storefront_relation_truncate AFTER TRUNCATE ON entity_relations FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('stories')"
    )

    for {table, from_type, from_key, to_type, to_key, metadata?} <- @pairs do
      payload =
        cond do
          table == "popular_products" -> "jsonb_build_object('position', position)"
          metadata? -> "'{}'::jsonb"
          true -> "'{}'::jsonb"
        end

      times = if metadata?, do: "inserted_at, updated_at", else: "now(), now()"
      id_column = if table == "popular_products", do: "id, ", else: ""
      id_value = if table == "popular_products", do: "id, ", else: ""

      execute(
        "INSERT INTO entity_relations (#{id_column}from_entity_type, from_id, to_entity_type, to_id, payload, inserted_at, updated_at) SELECT #{id_value}'#{from_type}', #{from_key}, '#{to_type}', #{to_key}, #{payload}, #{times} FROM #{table}"
      )

      execute("""
      DO $$ BEGIN IF EXISTS (
        SELECT #{from_key}, #{to_key} FROM #{table}
        EXCEPT SELECT from_id, to_id FROM entity_relations WHERE from_entity_type = '#{from_type}' AND to_entity_type = '#{to_type}'
      ) THEN RAISE EXCEPTION 'incomplete backfill: #{table}'; END IF; END; $$
      """)

      execute("""
      DO $$ BEGIN IF EXISTS (
        SELECT from_id, to_id FROM entity_relations
          WHERE from_entity_type = '#{from_type}' AND to_entity_type = '#{to_type}'
        EXCEPT ALL SELECT #{from_key}, #{to_key} FROM #{table}
      ) THEN RAISE EXCEPTION 'unexpected relation rows: #{table}'; END IF; END; $$
      """)

      if table == "popular_products" do
        execute("""
        DO $$ BEGIN IF EXISTS (
          SELECT id, product_id, branch_id, position, inserted_at, updated_at FROM popular_products
          EXCEPT ALL SELECT id, from_id, to_id, (payload->>'position')::integer, inserted_at, updated_at
            FROM entity_relations WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch'
        ) THEN RAISE EXCEPTION 'popular_products metadata mismatch'; END IF; END; $$
        """)
      end

      if table == "segment_manual_members" do
        execute("""
        DO $$ BEGIN IF EXISTS (
          SELECT segment_id, client_id, inserted_at, updated_at FROM segment_manual_members
          EXCEPT ALL SELECT from_id, to_id, inserted_at, updated_at
            FROM entity_relations WHERE from_entity_type = 'Segment' AND to_entity_type = 'Client'
        ) THEN RAISE EXCEPTION 'segment_manual_members metadata mismatch'; END IF; END; $$
        """)
      end

      execute("DROP TABLE #{table}")
    end
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("SET LOCAL statement_timeout = '120s'")

    for table <- ~w(segments marketing_policies products branches clients entity_relations) do
      execute("LOCK TABLE #{table} IN SHARE ROW EXCLUSIVE MODE")
    end

    for {table, from_type, from_key, to_type, to_key, _} <- @pairs do
      extra =
        cond do
          table == "popular_products" ->
            "id uuid PRIMARY KEY, position integer NOT NULL DEFAULT 0, inserted_at timestamp(0) NOT NULL, updated_at timestamp(0) NOT NULL,"

          table == "segment_manual_members" ->
            "inserted_at timestamp(0) NOT NULL, updated_at timestamp(0) NOT NULL,"

          true ->
            ""
        end

      execute(
        "CREATE TABLE #{table} (#{extra} #{from_key} uuid NOT NULL, #{to_key} uuid NOT NULL)"
      )

      {extra_columns, extra_select} =
        cond do
          table == "popular_products" ->
            {"id, position, inserted_at, updated_at,",
             "id, (payload->>'position')::integer, inserted_at, updated_at,"}

          table == "segment_manual_members" ->
            {"inserted_at, updated_at,", "inserted_at, updated_at,"}

          true ->
            {"", ""}
        end

      execute(
        "INSERT INTO #{table} (#{extra_columns} #{from_key}, #{to_key}) SELECT #{extra_select} from_id, to_id FROM entity_relations WHERE from_entity_type = '#{from_type}' AND to_entity_type = '#{to_type}'"
      )

      if table == "popular_products" do
        execute(
          "CREATE UNIQUE INDEX popular_products_branch_id_product_id_index ON popular_products (branch_id, product_id)"
        )
      else
        execute(
          "CREATE UNIQUE INDEX #{table}_#{from_key}_#{to_key}_index ON #{table} (#{from_key}, #{to_key})"
        )
      end

      if table == "segment_branches",
        do:
          execute("CREATE INDEX segment_branches_branch_id_index ON segment_branches (branch_id)")

      if table == "popular_products",
        do:
          execute(
            "CREATE INDEX popular_products_branch_id_position_index ON popular_products (branch_id, position)"
          )

      source_table =
        case from_type do
          "Segment" -> "segments"
          "MarketingPolicy" -> "marketing_policies"
          "Product" -> "products"
        end

      target_table =
        case to_type do
          "Branch" -> "branches"
          "Client" -> "clients"
          "Segment" -> "segments"
        end

      target_action =
        if table in ["segment_branches", "segment_manual_members", "popular_products"],
          do: "ON DELETE CASCADE",
          else: ""

      execute(
        "ALTER TABLE #{table} ADD FOREIGN KEY (#{from_key}) REFERENCES #{source_table}(id) ON DELETE CASCADE"
      )

      execute(
        "ALTER TABLE #{table} ADD FOREIGN KEY (#{to_key}) REFERENCES #{target_table}(id) #{target_action}"
      )
    end

    for action <- ~w(insert update delete) do
      execute("DROP TRIGGER storefront_relation_revision_#{action} ON entity_relations")
    end

    execute("DROP TRIGGER storefront_relation_truncate ON entity_relations")
    execute("DROP FUNCTION storefront_relation_revision()")

    execute(
      "CREATE TRIGGER storefront_global_revision AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON entity_relations FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('stories')"
    )

    execute(
      "CREATE TRIGGER storefront_global_revision AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON popular_products FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('menu')"
    )

    for {table, from_type, from_key, to_type, to_key, _} <- @pairs do
      execute("""
      DO $$ BEGIN IF EXISTS (
        SELECT from_id, to_id FROM entity_relations
        WHERE from_entity_type = '#{from_type}' AND to_entity_type = '#{to_type}'
        EXCEPT ALL SELECT #{from_key}, #{to_key} FROM #{table}
      ) OR EXISTS (
        SELECT #{from_key}, #{to_key} FROM #{table}
        EXCEPT ALL SELECT from_id, to_id FROM entity_relations
        WHERE from_entity_type = '#{from_type}' AND to_entity_type = '#{to_type}'
      ) THEN RAISE EXCEPTION 'incomplete rollback: #{table}'; END IF; END; $$
      """)
    end

    execute("""
    DO $$ BEGIN IF EXISTS (
      SELECT id, product_id, branch_id, position, inserted_at, updated_at FROM popular_products
      EXCEPT ALL SELECT id, from_id, to_id, (payload->>'position')::integer, inserted_at, updated_at
      FROM entity_relations WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch'
    ) OR EXISTS (
      SELECT id, from_id, to_id, (payload->>'position')::integer, inserted_at, updated_at
      FROM entity_relations WHERE from_entity_type = 'Product' AND to_entity_type = 'Branch'
      EXCEPT ALL SELECT id, product_id, branch_id, position, inserted_at, updated_at FROM popular_products
    ) THEN RAISE EXCEPTION 'incomplete popular_products rollback'; END IF; END; $$
    """)

    execute("""
    DO $$ BEGIN IF EXISTS (
      SELECT segment_id, client_id, inserted_at, updated_at FROM segment_manual_members
      EXCEPT ALL SELECT from_id, to_id, inserted_at, updated_at FROM entity_relations
      WHERE from_entity_type = 'Segment' AND to_entity_type = 'Client'
    ) OR EXISTS (
      SELECT from_id, to_id, inserted_at, updated_at FROM entity_relations
      WHERE from_entity_type = 'Segment' AND to_entity_type = 'Client'
      EXCEPT ALL SELECT segment_id, client_id, inserted_at, updated_at FROM segment_manual_members
    ) THEN RAISE EXCEPTION 'incomplete segment_manual_members rollback'; END IF; END; $$
    """)

    execute(
      "DELETE FROM entity_relations WHERE (from_entity_type, to_entity_type) IN (('Segment','Branch'),('Segment','Client'),('MarketingPolicy','Branch'),('MarketingPolicy','Client'),('MarketingPolicy','Segment'),('Product','Branch'))"
    )

    for column <-
          ~w(source_segment_id source_policy_id source_product_id target_branch_cascade_id target_branch_restrict_id target_client_cascade_id target_client_restrict_id target_segment_restrict_id) do
      execute("DROP INDEX entity_relations_#{column}_index")
      execute("ALTER TABLE entity_relations DROP CONSTRAINT entity_relations_#{column}_fkey")
      execute("ALTER TABLE entity_relations DROP COLUMN #{column}")
    end

    execute("DROP INDEX entity_relations_popular_position_index")
    execute("DROP INDEX entity_relations_source_branch_id_index")
    execute("ALTER TABLE entity_relations DROP CONSTRAINT entity_relations_branch_fkey")
    execute("ALTER TABLE entity_relations DROP COLUMN source_branch_id")

    execute(
      "ALTER TABLE entity_relations ADD CONSTRAINT entity_relations_branch_fkey FOREIGN KEY (from_id) REFERENCES branches(id) ON DELETE CASCADE"
    )

    execute(
      "ALTER TABLE entity_relations DROP CONSTRAINT entity_relations_cross_module_payload_check"
    )

    execute("ALTER TABLE entity_relations DROP CONSTRAINT entity_relations_catalog_pair_check")

    execute(
      "ALTER TABLE entity_relations ADD CONSTRAINT entity_relations_catalog_pair_check CHECK (from_entity_type = 'Branch' AND to_entity_type IN ('Product','Category','Stock'))"
    )
  end
end
