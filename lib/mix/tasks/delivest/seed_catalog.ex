defmodule Mix.Tasks.Delivest.SeedCatalog do
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Mix.Task
  require Delivest.MaintenanceTask

  @shortdoc "Seeds the first branch with the example catalog and product photos from priv/images"

  @impl Mix.Task
  def run(args) do
    Delivest.MaintenanceTask.scoped :seed_catalog do
      run_authorized(args)
    end
  end

  defp run_authorized(_args) do
    Mix.Task.run("app.start")
    Delivest.ExampleSeed.seed_catalog()
  end
end
