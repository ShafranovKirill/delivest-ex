defmodule Mix.Tasks.Api.Export do
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Mix.Task
  require Delivest.MaintenanceTask

  @shortdoc "Export public or Scalar API OpenAPI JSON without starting the app"

  @impl Mix.Task
  def run(args) do
    Delivest.MaintenanceTask.scoped :api_export do
      run_authorized(args)
    end
  end

  defp run_authorized(args) do
    {opts, rest} = OptionParser.parse!(args, strict: [scalar: :boolean, output: :string])

    if rest != [], do: Mix.raise("Usage: mix api.export [--scalar] [--output PATH]")

    Mix.Task.run("app.config")
    Mix.Task.run("compile", ["--quiet"])

    spec =
      if opts[:scalar],
        do: DelivestWeb.ApiCatalog.scalar_spec(),
        else: DelivestWeb.ApiCatalog.public_spec()

    json = Jason.encode!(spec, pretty: true) <> "\n"

    if path = opts[:output] do
      File.write!(path, json)
      Mix.shell().info("Wrote #{path}")
    else
      IO.write(json)
    end
  end
end
