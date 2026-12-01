defmodule Delivest.Repo.Migrations.MarketingExperiments do
  use Ecto.Migration

  def change do
    alter table(:marketing_policies) do
      add :experiment_mode, :string, null: false, default: "none"
      add :holdout_percent, :integer, null: false, default: 0
    end

    create constraint(:marketing_policies, :marketing_holdout_percent_range,
             check: "holdout_percent BETWEEN 0 AND 50"
           )

    create constraint(:marketing_policies, :marketing_experiment_mode_valid,
             check: "experiment_mode IN ('none', 'message', 'offer')"
           )

    create table(:marketing_experiment_assignments, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :policy_id, references(:marketing_policies, type: :binary_id, on_delete: :delete_all),
        null: false

      add :client_id, references(:clients, type: :binary_id), null: false
      add :cycle_order_id, references(:orders, type: :binary_id), null: false
      add :policy_revision, :integer, null: false
      add :arm, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(
             :marketing_experiment_assignments,
             [:policy_id, :client_id],
             name: :marketing_experiment_assignment_unique
           )

    create constraint(:marketing_experiment_assignments, :marketing_experiment_arm_valid,
             check: "arm IN ('control', 'treatment')"
           )
  end
end
