defmodule Mix.Tasks.Delivest.CreateAdmin do
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Mix.Task

  @shortdoc "Creates an administrator with ADMIN_PASSWORD or a generated password"

  @impl Mix.Task
  def run(_args) do
    case Delivest.Release.create_admin() do
      {:ok, {:ok, _staff}, _apps} -> :ok
      _ -> Mix.raise("Failed to create administrator")
    end
  end
end
