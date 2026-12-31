defmodule Delivest.Repo.Migrations.GuardCatalogEntityRelations do
  use Ecto.Migration

  @moduledoc """
  Install typed foreign keys for the closed Branch -> Product/Category/Stock registry.

  The preflight deliberately fails on historical structural damage. It neither
  removes nor rewrites rows. Soft-deleted endpoints remain valid historical rows.
  Run the read-only entity-relations audit and resolve any anomalies separately.
  """

  def up do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("SET LOCAL statement_timeout = '30s'")

    # Keep the preflight and the addition of NOT VALID constraints in one snapshot.
    # Lock parents first, as application writers lock the target before the branch.
    for table <- ~w(products categories stocks branches) do
      execute("LOCK TABLE #{table} IN SHARE ROW EXCLUSIVE MODE")
    end

    execute("LOCK TABLE entity_relations IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    DECLARE invalid_count bigint;
    BEGIN
      SELECT count(*) INTO invalid_count
      FROM entity_relations r
      LEFT JOIN branches b ON b.id = r.from_id
      LEFT JOIN products p ON p.id = r.to_id AND r.to_entity_type = 'Product'
      LEFT JOIN categories c ON c.id = r.to_id AND r.to_entity_type = 'Category'
      LEFT JOIN stocks s ON s.id = r.to_id AND r.to_entity_type = 'Stock'
      WHERE r.from_entity_type <> 'Branch'
         OR r.to_entity_type NOT IN ('Product', 'Category', 'Stock')
         OR b.id IS NULL
         OR (r.to_entity_type = 'Product' AND p.id IS NULL)
         OR (r.to_entity_type = 'Category' AND c.id IS NULL)
         OR (r.to_entity_type = 'Stock' AND s.id IS NULL)
         OR r.payload IS NULL OR jsonb_typeof(r.payload) <> 'object';

      IF invalid_count > 0 THEN
        RAISE EXCEPTION 'entity_relations: % structurally invalid historical rows; run docs/tasks/entity-relations/audit.sql and resolve explicitly', invalid_count;
      END IF;
    END $$
    """)

    # STORED generated columns rewrite the relation table while this short
    # bounded exclusive lock is held; size and lock duration must be assessed
    # on the release snapshot before scheduling the migration.
    execute("""
    ALTER TABLE entity_relations
      ADD COLUMN product_id uuid GENERATED ALWAYS AS
        (CASE WHEN to_entity_type = 'Product' THEN to_id END) STORED,
      ADD COLUMN category_id uuid GENERATED ALWAYS AS
        (CASE WHEN to_entity_type = 'Category' THEN to_id END) STORED,
      ADD COLUMN stock_id uuid GENERATED ALWAYS AS
        (CASE WHEN to_entity_type = 'Stock' THEN to_id END) STORED
    """)

    execute("""
    ALTER TABLE entity_relations
      ADD CONSTRAINT entity_relations_catalog_pair_check
        CHECK (from_entity_type = 'Branch' AND to_entity_type IN ('Product', 'Category', 'Stock')) NOT VALID,
      ADD CONSTRAINT entity_relations_payload_object_check
        CHECK (payload IS NOT NULL AND jsonb_typeof(payload) = 'object') NOT VALID,
      ADD CONSTRAINT entity_relations_branch_fkey
        FOREIGN KEY (from_id) REFERENCES branches(id) ON DELETE CASCADE NOT VALID,
      ADD CONSTRAINT entity_relations_product_fkey
        FOREIGN KEY (product_id) REFERENCES products(id) ON DELETE CASCADE NOT VALID,
      ADD CONSTRAINT entity_relations_category_fkey
        FOREIGN KEY (category_id) REFERENCES categories(id) ON DELETE CASCADE NOT VALID,
      ADD CONSTRAINT entity_relations_stock_fkey
        FOREIGN KEY (stock_id) REFERENCES stocks(id) ON DELETE CASCADE NOT VALID
    """)

    # FK cascades search by their actual columns. The pre-existing polymorphic
    # indexes do not start with from_id or with these generated columns.
    execute("CREATE INDEX entity_relations_branch_fk_index ON entity_relations (from_id)")

    execute(
      "CREATE INDEX entity_relations_product_fk_index ON entity_relations (product_id) WHERE product_id IS NOT NULL"
    )

    execute(
      "CREATE INDEX entity_relations_category_fk_index ON entity_relations (category_id) WHERE category_id IS NOT NULL"
    )

    execute(
      "CREATE INDEX entity_relations_stock_fk_index ON entity_relations (stock_id) WHERE stock_id IS NOT NULL"
    )

    execute("""
    CREATE FUNCTION catalog_entity_relation_live_endpoints() RETURNS trigger
    LANGUAGE plpgsql AS $$
    DECLARE endpoint_exists boolean;
    BEGIN
      IF TG_OP = 'UPDATE' AND NEW.from_entity_type = OLD.from_entity_type
         AND NEW.from_id = OLD.from_id AND NEW.to_entity_type = OLD.to_entity_type
         AND NEW.to_id = OLD.to_id THEN
        RETURN NEW;
      END IF;

      IF NEW.from_entity_type <> 'Branch'
         OR NEW.to_entity_type NOT IN ('Product', 'Category', 'Stock') THEN
        RETURN NEW; -- The CHECK constraint reports the invalid pair.
      END IF;

      IF NEW.to_entity_type = 'Product' THEN
        SELECT deleted_at IS NULL INTO endpoint_exists
        FROM products WHERE id = NEW.to_id FOR UPDATE;
      ELSIF NEW.to_entity_type = 'Category' THEN
        SELECT true INTO endpoint_exists
        FROM categories WHERE id = NEW.to_id FOR UPDATE;
      ELSE
        SELECT true INTO endpoint_exists
        FROM stocks WHERE id = NEW.to_id FOR UPDATE;
      END IF;

      IF endpoint_exists IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'cannot attach absent or archived %', NEW.to_entity_type USING ERRCODE = '23503';
      END IF;

      SELECT deleted_at IS NULL INTO endpoint_exists
      FROM branches WHERE id = NEW.from_id FOR NO KEY UPDATE;

      IF endpoint_exists IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'cannot attach absent or archived Branch' USING ERRCODE = '23503';
      END IF;

      -- A concurrent delete cannot pass these row locks and commit an orphan.
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER catalog_entity_relation_live_endpoints
    BEFORE INSERT OR UPDATE OF from_entity_type, from_id, to_entity_type, to_id
    ON entity_relations FOR EACH ROW
    EXECUTE FUNCTION catalog_entity_relation_live_endpoints()
    """)
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("DROP TRIGGER catalog_entity_relation_live_endpoints ON entity_relations")
    execute("DROP FUNCTION catalog_entity_relation_live_endpoints()")

    for name <- ~w(entity_relations_branch_fkey entity_relations_product_fkey
                   entity_relations_category_fkey entity_relations_stock_fkey
                   entity_relations_catalog_pair_check entity_relations_payload_object_check) do
      execute("ALTER TABLE entity_relations DROP CONSTRAINT #{name}")
    end

    for name <- ~w(entity_relations_branch_fk_index entity_relations_product_fk_index
                   entity_relations_category_fk_index entity_relations_stock_fk_index) do
      execute("DROP INDEX #{name}")
    end

    execute(
      "ALTER TABLE entity_relations DROP COLUMN product_id, DROP COLUMN category_id, DROP COLUMN stock_id"
    )
  end
end
