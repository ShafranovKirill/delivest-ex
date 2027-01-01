defmodule Mix.Tasks.Delivest.SeedRoles do
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Mix.Task
  require Delivest.MaintenanceTask

  alias Delivest.Identity.RolePresets

  @shortdoc "Seeds the preset roles that are missing"

  @impl Mix.Task
  def run(args) do
    Delivest.MaintenanceTask.scoped :seed_roles do
      run_authorized(args)
    end
  end

  defp run_authorized(_args) do
    Mix.Task.run("app.start")

    Enum.each(RolePresets.seed(), fn {result, name} ->
      Mix.shell().info("-> #{result}: #{name}")
    end)

    Mix.shell().info("Roles seeding completed.")
  end
end
