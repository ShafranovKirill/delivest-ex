defmodule Delivest.Repo.Migrations.MarketingReportPlatform do
  use Ecto.Migration

  def change do
    alter table(:marketing_report_links) do
      add :checkout_platform, :string, null: false, default: "unknown"
    end

    alter table(:marketing_report_daily) do
      add :linked_web_orders, :integer, null: false, default: 0
      add :linked_android_orders, :integer, null: false, default: 0
      add :linked_unknown_orders, :integer, null: false, default: 0
      add :native_push_provider_accepted, :integer, null: false, default: 0
      add :native_push_unknown, :integer, null: false, default: 0
      add :native_push_skipped, :integer, null: false, default: 0
    end
  end
end
