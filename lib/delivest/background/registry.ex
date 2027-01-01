defmodule Delivest.Background.Registry do
  @moduledoc "Allowlist of optional calculations implementing `Delivest.Background.Handler`."
  def fetch(kind), do: Map.fetch(all(), kind)
  def all, do: Application.fetch_env!(:delivest, :background_tasks)

  def tasks_for_feature(feature),
    do: Enum.filter(all(), fn {_kind, task} -> task.feature == feature end)

  def feature_disabled(feature, scope) do
    Enum.each(tasks_for_feature(feature), fn {_kind, task} ->
      if Code.ensure_loaded?(task.handler) and function_exported?(task.handler, :on_disable, 1),
        do: task.handler.on_disable(scope)
    end)

    :ok
  end
end
