defmodule Delivest.Repo.Migrations.ScopeCatalogMenuRevisions do
  use Ecto.Migration

  def up do
    for table <- ~w(products categories entity_relations product_modifier_groups) do
      execute("DROP TRIGGER storefront_global_revision ON #{table}")
    end

    execute("""
    CREATE TRIGGER storefront_global_revision AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON products FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('stories')
    """)

    execute("""
    CREATE TRIGGER storefront_global_revision AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE
    ON entity_relations FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('stories')
    """)

    execute("""
    CREATE FUNCTION storefront_catalog_menu_revision() RETURNS trigger AS $$
    DECLARE
      old_row jsonb := CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE to_jsonb(OLD) END;
      new_row jsonb := CASE WHEN TG_OP = 'DELETE' THEN NULL ELSE to_jsonb(NEW) END;
      owner_type text;
      branch_id uuid;
    BEGIN
      IF TG_TABLE_NAME = 'entity_relations' THEN
        IF old_row->>'from_entity_type' = 'Branch' AND
           old_row->>'to_entity_type' IN ('Product', 'Category') THEN
          PERFORM storefront_bump_menu_for_branch(old_row->>'from_id');
        END IF;
        IF new_row->>'from_entity_type' = 'Branch' AND
           new_row->>'to_entity_type' IN ('Product', 'Category') THEN
          PERFORM storefront_bump_menu_for_branch(new_row->>'from_id');
        END IF;
        RETURN NULL;
      END IF;

      owner_type := CASE WHEN TG_TABLE_NAME = 'categories' THEN 'Category' ELSE 'Product' END;
      FOR branch_id IN
        SELECT DISTINCT from_id FROM entity_relations
        WHERE from_entity_type = 'Branch' AND to_entity_type = owner_type
          AND to_id IN (
            COALESCE((old_row->>CASE WHEN TG_TABLE_NAME = 'product_modifier_groups' THEN 'product_id' ELSE 'id' END)::uuid,
                     (new_row->>CASE WHEN TG_TABLE_NAME = 'product_modifier_groups' THEN 'product_id' ELSE 'id' END)::uuid),
            COALESCE((new_row->>CASE WHEN TG_TABLE_NAME = 'product_modifier_groups' THEN 'product_id' ELSE 'id' END)::uuid,
                     (old_row->>CASE WHEN TG_TABLE_NAME = 'product_modifier_groups' THEN 'product_id' ELSE 'id' END)::uuid)
          )
      LOOP
        PERFORM storefront_bump_menu_for_branch(branch_id::text);
      END LOOP;
      RETURN NULL;
    END;
    $$ LANGUAGE plpgsql
    """)

    for table <- ~w(products categories entity_relations product_modifier_groups) do
      execute("""
      CREATE TRIGGER storefront_catalog_menu_revision AFTER INSERT OR UPDATE OR DELETE
      ON #{table} FOR EACH ROW EXECUTE FUNCTION storefront_catalog_menu_revision()
      """)

      execute("""
      CREATE TRIGGER storefront_catalog_menu_truncate AFTER TRUNCATE
      ON #{table} FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('menu')
      """)
    end
  end

  def down do
    for table <- ~w(products categories entity_relations product_modifier_groups) do
      execute("DROP TRIGGER storefront_catalog_menu_revision ON #{table}")
      execute("DROP TRIGGER storefront_catalog_menu_truncate ON #{table}")
    end

    execute("DROP FUNCTION storefront_catalog_menu_revision()")
    execute("DROP TRIGGER storefront_global_revision ON products")
    execute("DROP TRIGGER storefront_global_revision ON entity_relations")

    for {table, sections} <- [
          {"products", "menu,stories"},
          {"categories", "menu"},
          {"entity_relations", "menu,stories"},
          {"product_modifier_groups", "menu"}
        ] do
      execute("""
      CREATE TRIGGER storefront_global_revision AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE
      ON #{table} FOR EACH STATEMENT EXECUTE FUNCTION storefront_bump_revision('#{sections}')
      """)
    end
  end
end
