defmodule Delivest.Repo.Migrations.CreateMobileRegistry do
  use Ecto.Migration

  def change do
    create table(:mobile_applications, primary_key: false) do
      add :app_id, :binary_id, primary_key: true
      add :application_id, :string, null: false
      add :brand, :string, null: false
      add :environment, :string, null: false
      add :api_domain, :string, null: false
      add :links_domain, :string, null: false
      add :certificate_fingerprints, {:array, :string}, null: false
      add :push_project_id, :string
      add :rustore_url, :string
      add :published_version, :string
      add :active, :boolean, null: false, default: true
      add :registry_revision, :bigint, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:mobile_applications, [:environment])
    create unique_index(:mobile_applications, [:application_id])
  end
end
