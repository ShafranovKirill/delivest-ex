defmodule Delivest.Repo.Migrations.IndexActiveOrders do
  use Ecto.Migration

  def change do
    execute(
      "CREATE INDEX orders_active_client_page_idx ON orders (client_id, inserted_at DESC, id DESC) WHERE deleted_at IS NULL AND status NOT IN ('completed', 'cancelled')",
      "DROP INDEX orders_active_client_page_idx"
    )

    execute(
      "CREATE INDEX orders_active_session_page_idx ON orders (session_id, inserted_at DESC, id DESC) WHERE deleted_at IS NULL AND status NOT IN ('completed', 'cancelled')",
      "DROP INDEX orders_active_session_page_idx"
    )

    execute(
      "CREATE INDEX orders_active_branch_page_idx ON orders (branch_id, inserted_at DESC, id DESC) WHERE deleted_at IS NULL AND status NOT IN ('completed', 'cancelled')",
      "DROP INDEX orders_active_branch_page_idx"
    )
  end
end
