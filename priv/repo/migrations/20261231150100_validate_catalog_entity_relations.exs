defmodule Delivest.Repo.Migrations.ValidateCatalogEntityRelations do
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("SET LOCAL statement_timeout = '30s'")

    for name <- ~w(entity_relations_catalog_pair_check entity_relations_payload_object_check
                   entity_relations_branch_fkey entity_relations_product_fkey
                   entity_relations_category_fkey entity_relations_stock_fkey) do
      execute("ALTER TABLE entity_relations VALIDATE CONSTRAINT #{name}")
    end
  end

  def down do
    # Validation does not change the constraint's write behavior. The previous
    # migration owns its removal on rollback.
    :ok
  end
end
