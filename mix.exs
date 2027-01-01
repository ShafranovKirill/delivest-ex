defmodule Delivest.MixProject do
  use Mix.Project

  def project do
    [
      app: :delivest,
      version: "0.1.0",
      elixir: "~> 1.19.5",
      relations: [
        main: [
          registry: Delivest.Relations.Directory,
          modules: fn ->
            case Application.load(:delivest) do
              :ok -> :ok
              {:error, {:already_loaded, :delivest}} -> :ok
            end

            Application.spec(:delivest, :modules)
          end,
          markdown: "docs/relations.md",
          manifest: "docs/relations.json",
          transitions:
            Map.new(
              ~w(ownership.branch_products ownership.product_owners ownership.branch_categories ownership.category_owners),
              fn key ->
                {key,
                 %{
                   from: 1,
                   to: 2,
                   plan:
                     "Deploy ownership readers and providers together. No stored cursors or schema changes."
                 }}
              end
            )
        ]
      ],
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit],
        flags: ["-Wno_opaque"],
        ignore_warnings: ".dialyzer_ignore.exs"
      ],
      compilers: compilers(Mix.env()),
      leex_options: [error_location: :column],
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Delivest.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.9"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:swoosh, "~> 1.16"},
      {:eqrcode, "~> 0.2.1"},
      {:chromic_pdf, "~> 1.17"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.5"},
      {:argon2_elixir, "~> 4.0"},
      {:flop, "~> 0.25.0"},
      {:cachex, "~> 4.1"},
      {:ex_machina, "~> 2.7.0", only: :test},
      {:dotenv_parser, "~> 2.0", only: [:dev, :test]},
      {:ex_aws, "~> 2.7"},
      {:ex_aws_s3, "~> 2.5"},
      {:hackney, "~> 4.0"},
      {:sweet_xml, "~> 0.7"},
      {:cors_plug, "~> 3.0"},
      {:open_api_spex, "~> 3.18"},
      {:oban, "~> 2.18"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:tz, "~> 0.28"},
      {:vix, "~> 0.35"},
      {:igniter, "~> 0.5", only: [:dev]},
      {:boundary, "== 0.11.0", runtime: false},
      {:relix_relations, "~> 0.2.0"}
    ]
  end

  defp compilers(:test), do: [:leex, :yecc, :phoenix_live_view] ++ Mix.compilers()
  defp compilers(_), do: [:boundary, :leex, :yecc, :phoenix_live_view] ++ Mix.compilers()

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      "ecto.migrate": [&prepare_ui_migration_history/1, "ecto.migrate"],
      "ecto.rollback": [&prepare_ui_migration_history/1, "ecto.rollback"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": [
        "compile",
        "tailwind delivest",
        "esbuild delivest",
        "esbuild shadcn_staff"
      ],
      "assets.deploy": [
        "tailwind delivest --minify",
        "esbuild delivest --minify",
        "esbuild shadcn_staff --minify",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "admin.inventory --check",
        "cmd python3 scripts/admin_ui_guard.py --selftest",
        "cmd python3 scripts/admin_ui_guard.py",
        "cmd python3 scripts/admin_ui_audit.py --check",
        "credo --strict",
        "test"
      ]
    ]
  end

  defp prepare_ui_migration_history(_args) do
    Mix.Task.run("app.config")
    Mix.Task.run("compile")
    Delivest.Repo.UiMigrationHistory.prepare!()
  end
end
