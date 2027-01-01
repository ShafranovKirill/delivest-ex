defmodule Mix.Tasks.Delivest.SeedBranch do
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Mix.Task
  require Delivest.MaintenanceTask

  @shortdoc "Fills the first branch info and the franchise settings with example data"

  @impl Mix.Task
  def run(args) do
    Delivest.MaintenanceTask.scoped :seed_branch do
      run_authorized(args)
    end
  end

  defp run_authorized(_args) do
    Mix.Task.run("app.start")
    Delivest.ExampleSeed.seed_branch()
  end
end
