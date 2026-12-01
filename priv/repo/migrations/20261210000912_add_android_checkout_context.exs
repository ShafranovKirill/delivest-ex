defmodule Delivest.Repo.Migrations.AddAndroidCheckoutContext do
  use Ecto.Migration

  def change do
    alter table(:orders) do
      add :checkout_platform, :string
      add :mobile_app_id, references(:mobile_applications, column: :app_id, type: :binary_id)
      add :mobile_session_id, references(:mobile_sessions, type: :binary_id)
    end
  end
end
