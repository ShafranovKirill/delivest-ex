defmodule Mix.Tasks.Delivest.SeedStocks do
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Mix.Task
  require Delivest.MaintenanceTask

  @shortdoc "Seeds the first branch with the example promotions and their photos from priv/images"

  @impl Mix.Task
  def run(args) do
    Delivest.MaintenanceTask.scoped :seed_stocks do
      run_authorized(args)
    end
  end

  defp run_authorized(_args) do
    Mix.Task.run("app.start")
    Delivest.ExampleSeed.seed_stocks()
  end
end
