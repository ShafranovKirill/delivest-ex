defmodule Delivest.Events.Registry do
  @default_modules Application.compile_env(:delivest, :event_subscribers, [])

  def modules, do: Application.get_env(:delivest, :event_subscribers, @default_modules)

  def listening(type), do: Enum.filter(modules(), &(type in &1.events()))

  def fetch(key) do
    case Enum.find(modules(), &(to_string(&1.key()) == to_string(key))) do
      nil -> {:error, :unknown_subscriber}
      module -> {:ok, module}
    end
  end

  def replayed(event) do
    case Application.get_env(:delivest, :event_delivery_replay) do
      nil -> :ok
      module -> module.replayed(event)
    end
  end

  def queue(key) do
    case fetch(key) do
      {:ok, module} -> if function_exported?(module, :queue, 0), do: module.queue(), else: :events
      {:error, _} -> :events
    end
  end
end
