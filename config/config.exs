# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :delivest,
  attribution_provider: Delivest.Integrations.YandexAds,
  segments_policy_impact: Delivest.Marketing.SegmentImpact,
  notification_sources: %{"marketing_reward" => {Delivest.Marketing, "marketing_policies"}},
  http_journal: Delivest.Integrations.Journal,
  http_journal_mask: Delivest.Integrations.Journal.Mask,
  catalog_channels: Delivest.Integrations.Channels,
  stops_channels: Delivest.Integrations.Channels,
  integration_endpoint: DelivestWeb.Endpoint,
  integration_seo_origin: DelivestWeb.Seo.SeoSite,
  integration_advertising_destination: DelivestWeb.AdvertisingDestination,
  integration_gettext_backend: Delivest.Gettext

config :delivest, maintenance_release: Delivest.Release

config :delivest, :catalog_product_rewards_policy, Delivest.Loyalty.ProductPolicy

config :delivest, ownership_policy: Delivest.Net.RelationPolicy

config :delivest,
  event_subscribers: [
    Delivest.Couriers.OrderSubscriber,
    Delivest.Oms.Kitchen.OrderSubscriber,
    Delivest.Push.OrderSubscriber,
    Delivest.Integrations.Crm.OrderSubscriber,
    Delivest.Fiscal.OrderSubscriber,
    Delivest.Payments.OrderSubscriber,
    Delivest.Loyalty.OrderSubscriber
  ],
  event_delivery_replay: Delivest.Oms.Orders.Notifier

# The application assembly selects optional calculations and maintenance jobs.
# Keep their persisted keys and cadence stable across rolling deployments.
analytics_dispatch_budget = 300
analytics_run_budget = 120

config :delivest,
  background_feature_disabled_handlers: [Delivest.Notifications.SourceRegistry],
  maintenance_branch_eligibility: %{
    "frontpad_stop_refresh" => Delivest.Integrations.Crm.FrontpadStopRefresh
  },
  background_tasks: %{
    "analytics.funnel" => %{
      manual?: true,
      feature: "analytics_funnel",
      handler: Delivest.Analytics.Reports.Refresh,
      interval: 900 - analytics_dispatch_budget - analytics_run_budget,
      scope: :branch,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "analytics.links" => %{
      manual?: true,
      feature: "analytics_links",
      handler: Delivest.Analytics.Reports.Refresh,
      interval: 900 - analytics_dispatch_budget - analytics_run_budget,
      scope: :branch,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "analytics.extended" => %{
      manual?: true,
      schedule: :daily_03,
      feature: "analytics_extended",
      handler: Delivest.Analytics.Reports.Refresh,
      interval: 86_400 - analytics_dispatch_budget - analytics_run_budget,
      scope: :branch,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "marketing.preview" => %{
      manual?: true,
      schedule: :daily_03,
      feature: "marketing_policies",
      handler: Delivest.Marketing.Preview,
      interval: 86_400,
      scope: :franchise,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "marketing.report" => %{
      manual?: true,
      schedule: :daily_03,
      feature: "marketing_policies",
      handler: Delivest.Marketing.Report,
      interval: 86_400,
      scope: :franchise,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "notifications.dispatch" => %{
      feature: "notifications",
      handler: Delivest.Notifications.Dispatch,
      interval: 60,
      scope: :franchise,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "marketing.evaluate" => %{
      manual?: true,
      schedule: :daily_03,
      feature: "marketing_policies",
      handler: Delivest.Marketing.Evaluate,
      interval: 86_400,
      scope: :franchise,
      timeout: :timer.minutes(2),
      statement_timeout: :timer.seconds(20)
    },
    "segments.refresh" => %{
      manual?: true,
      schedule: :daily_03,
      feature: "segments",
      handler: Delivest.Segments.Refresh,
      interval: 86_400,
      scope: :franchise,
      timeout: :timer.minutes(15),
      statement_timeout: :timer.seconds(30)
    }
  },
  maintenance_tasks: [
    %{
      key: "frontpad_stop_refresh",
      worker: Delivest.Integrations.Crm.FrontpadStopRefresh.DailyAdapter,
      scope: :branch,
      hour: 6,
      max_attempts: 3
    },
    %{
      key: "cart_cleanup",
      worker: Delivest.Oms.Workers.CartCleanupWorker,
      scope: :global,
      hour: 3,
      max_attempts: 3
    },
    %{
      key: "loyalty_expire",
      worker: Delivest.Loyalty.ExpireWorker,
      scope: :global,
      hour: 3,
      max_attempts: 3
    },
    %{
      key: "logs_prune",
      worker: Delivest.Logs.PruneWorker,
      scope: :global,
      hour: 3,
      max_attempts: 3
    },
    %{
      key: "thumbnail_backfill",
      worker: Delivest.Media.Workers.ThumbnailBackfillWorker,
      scope: :global,
      hour: 3,
      max_attempts: 1
    }
  ]

config :phoenix,
       :filter_parameters,
       ~w(password secret token authorization code ms cid client_id yclid refresh_token measurement_token)

config :delivest, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  queues: [
    default: 5,
    notifications: 2,
    polling: 2,
    rkeeper_polling: 2,
    maintenance: 1,
    maintenance_schedule: 1,
    crm: 2,
    events: 10,
    payments: 2,
    fiscal: 2,
    background: 1,
    yandex_ads: 1
  ],
  lifeline: [rescue_after: {2, :hours}],
  pruner: [max_age: {1, :day}],
  crontab: [
    {"* * * * *", Delivest.Maintenance.DispatchWorker},
    {"5 * * * *", Delivest.Oms.Workers.StaleOrderWorker},
    {"* * * * *", Delivest.Integrations.Frontpad.ReconciliationScheduler},
    {"0 10 * * *", Delivest.Loyalty.ExpiryNoticeWorker},
    {"*/10 * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "crm_stops"}},
    {"*/5 * * * *", Delivest.Oms.Kitchen.DispatchWorker},
    {"* * * * *", Delivest.Payments.Online.PollWorker},
    {"17 4 * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "crm_catalog"}},
    {"*/10 * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "crm_silence"}},
    {"* * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "yandex_delivery"}},
    {"* * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "rkeeper"}},
    {"*/5 * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "yandex_eda_busy"}},
    {"11 * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "atol_kkt"}},
    {"23 * * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "dadata"}},
    {"41 4 * * *", Delivest.Integrations.Poller.Worker, args: %{poller: "yookassa_reconcile"}},
    {"*/5 * * * *", Delivest.Background.Dispatcher},
    {"*/5 * * * *", Delivest.Popular.RefreshWorker},
    {"13 * * * *", Delivest.Integrations.YandexAds.ScheduleWorker},
    {"30 3 * * *", Delivest.Analytics.SalesCacheWorker}
  ],
  repo: Delivest.Repo

config :elixir, :time_zone_database, Tz.TimeZoneDatabase

config :delivest, Delivest.Logs,
  enabled: true,
  level: :info,
  retention_days: 7,
  error_retention_days: 30

config :delivest, Delivest.Audit, retention_days: 180

config :delivest,
  ecto_repos: [Delivest.Repo],
  generators: [timestamp_type: :utc_datetime],
  auto_confirm_phone: false

# Configure the endpoint
config :delivest, DelivestWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: DelivestWeb.ErrorHTML, json: DelivestWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Delivest.PubSub,
  live_view: [signing_salt: "bwOWgWp0"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :delivest, Delivest.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  delivest: [
    args:
      ~w(js/app.js js/staff_login.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ],
  shadcn_staff: [
    args:
      ~w(js/shadcn_combobox.jsx js/shadcn_staff.jsx js/staff_select.jsx js/staff_command.jsx js/staff_menus.jsx js/staff_panels.jsx --bundle --format=esm --splitting --target=es2022 --outdir=../priv/static/assets/js --chunk-names=chunks/[name]-[hash] --alias:@=.),
    cd: Path.expand("../assets", __DIR__)
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  delivest: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :worker, :job_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

config :open_api_spex,
  default_spec: DelivestWeb.OpenApi,
  json_encoder: Jason

config :flop, repo: Delivest.Repo
