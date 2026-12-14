defmodule Delivest.Repo.Migrations.OrderFrontpadStopSnapshots do
  use Ecto.Migration

  def change do
    execute(
      "CREATE SEQUENCE frontpad_stop_request_seq",
      "DROP SEQUENCE frontpad_stop_request_seq"
    )

    alter table(:branch_info) do
      add :frontpad_stop_request_id, :bigint
    end
  end
end
