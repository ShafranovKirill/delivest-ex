import Config

config :delivest, yandex_rating_stub: true
config :delivest, Oban, testing: :manual
config :delivest, Delivest.Logs, enabled: false
config :delivest, Delivest.Storefront.Revisions, automatic_refresh: false

config :delivest, Delivest.Integrations.Frontpad, request_interval_ms: 0

config :delivest, Delivest.HTTP.Client,
  req_options: [plug: {Req.Test, Delivest.HTTP.Client}, retry: false]

config :delivest, Delivest.Push.Sender,
  req_options: [plug: {Req.Test, Delivest.Push.Sender}, retry: false]

config :delivest, Delivest.Push.Subscription, hosts: ["push.example.com"]

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :delivest, Delivest.Repo,
  username: "postgres",
  password: "postgres",
  hostname: System.get_env("TEST_DB_HOST", "localhost"),
  port: String.to_integer(System.get_env("TEST_DB_PORT", "5432")),
  database: "delivest_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # LiveView and worker bursts share sandbox connections in concurrent tests.
  queue_target: 1_000,
  queue_interval: 1_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :delivest, DelivestWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "QOubqJqQ6jFyIUQJso896vfHJKYKc7gdKMjOCHX4Z5aKeqdIYvQcBivPBtsiXtfM",
  server: false

# In test we don't send emails
config :delivest, Delivest.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :ex_aws,
  access_key_id: "test-access-key",
  secret_access_key: "test-secret-key",
  s3: [scheme: "http://", host: "s3.test", port: 8333],
  http_client: Delivest.S3Stub

config :delivest, Delivest.Media,
  public_bucket: "delivest",
  private_bucket: "delivest-private",
  public_host: "s3.test"

config :delivest, :extra_crm_providers, [Delivest.Integrations.TestCrm]
