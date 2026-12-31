defmodule Delivest.Repo.Migrations.AddStaffLastSelectedBranch do
  use Ecto.Migration

  def change do
    alter table(:staff) do
      add :last_selected_branch_id,
          references(:branches, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:staff, [:last_selected_branch_id])
  end
end
