import Config

if File.exists?(".env") do
  DotenvParser.load_file(".env")
end

# Admin credentials: read directly from OS environment at runtime
config :delivest,
  default_locale: System.get_env("DEFAULT_LOCALE") || "en"

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/delivest start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.

config :delivest, :version, System.get_env("APP_VERSION") || "dev"
config :delivest, :env, config_env()
config :delivest, :public_site_config_path, System.get_env("DELIVEST_PUBLIC_CONFIG_PATH")

if tokens = System.get_env("DELIVEST_RUSTORE_SERVICE_TOKENS") do
  case Jason.decode(tokens) do
    {:ok, tokens} when is_map(tokens) -> config :delivest, :rustore_service_tokens, tokens
    _ -> raise "DELIVEST_RUSTORE_SERVICE_TOKENS must be a JSON object"
  end
end

backup_dir =
  case System.get_env("INSTANCE_BACKUP_DIR") do
    nil -> if(config_env() == :dev, do: Path.expand("../.instance-backups", __DIR__))
    value -> value
  end

config :delivest,
  instance_backup_dir: backup_dir,
  instance_backup_managed: System.get_env("INSTANCE_BACKUP_MANAGED") == "true",
  instance_backup_monitor_enabled: System.get_env("INSTANCE_BACKUP_MONITOR_ENABLED") == "true",
  instance_backup_monitor_marker: System.get_env("INSTANCE_BACKUP_MONITOR_MARKER"),
  instance_backup_max_archive:
    String.to_integer(System.get_env("INSTANCE_BACKUP_MAX_ARCHIVE", "21474836480"))

config :delivest, Delivest.Integrations.Iiko,
  app_id: System.get_env("IIKO_APP_ID"),
  client_secret: System.get_env("IIKO_CLIENT_SECRET")

config :delivest, Delivest.Integrations.Rkeeper, token: System.get_env("RKEEPER_TOKEN")

config :delivest, Delivest.Integrations.AtolOnline,
  host: System.get_env("ATOL_HOST"),
  kkt_host: System.get_env("ATOL_KKT_HOST")

client_origin = System.get_env("CLIENT_ORIGIN") || "http://localhost:3000"

config :delivest, :client_origin, String.trim_trailing(client_origin, "/")

config :cors_plug,
  origin: [client_origin],
  credentials: true,
  methods: ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
  headers: ["Authorization", "Content-Type", "Accept", "X-Requested-With", "Idempotency-Key"]

if System.get_env("PHX_SERVER") do
  config :delivest, DelivestWeb.Endpoint, server: true
end

config :delivest, DelivestWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :delivest, DelivestWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg|csv|tsv)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/delivest_web/router\.ex$",
        ~r"lib/delivest_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :delivest, Delivest.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :delivest, DelivestWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  get_env! = fn var_name ->
    System.get_env(var_name) || raise("#{var_name} is missing")
  end

  s3_scheme = System.get_env("S3_SCHEME", "https://")

  internal_port =
    System.get_env("S3_PORT_EXTERNAL") ||
      if(s3_scheme == "http://", do: System.get_env("S3_PORT"), else: nil)

  s3_port =
    case internal_port do
      nil -> nil
      "" -> nil
      port_str -> String.to_integer(port_str)
    end

  public_scheme = System.get_env("S3_PUBLIC_SCHEME") || s3_scheme

  public_port =
    case System.get_env("S3_PUBLIC_PORT") do
      nil -> if(public_scheme == s3_scheme, do: s3_port, else: nil)
      "" -> nil
      port_str -> String.to_integer(port_str)
    end

  config :ex_aws,
    access_key_id: get_env!.("S3_ACCESS_KEY"),
    secret_access_key: get_env!.("S3_SECRET_KEY"),
    s3: [
      scheme: s3_scheme,
      host: System.get_env("S3_HOST", "delivest-s3.shafranov.tech"),
      port: s3_port
    ]

  config :delivest, Delivest.Media,
    private_bucket: System.get_env("S3_PRIVATE_BUCKET", "delivest-private"),
    public_bucket: System.get_env("S3_BUCKET", "delivest"),
    public_host: System.get_env("S3_PUBLIC_HOST", "delivest-s3.shafranov.tech"),
    public_scheme: public_scheme,
    public_port: public_port

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :delivest, DelivestWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :delivest, DelivestWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :delivest, Delivest.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
