defmodule DelivestWeb.LucideIcons do
  @moduledoc "Pinned Lucide SVG geometry with compatibility aliases for existing icon inputs."

  @data_path Path.expand("../../../priv/lucide/icons.json", __DIR__)
  @external_resource @data_path
  @data @data_path |> File.read!() |> Jason.decode!()
  @icons @data["icons"]
  @aliases @data["aliases"]

  def names, do: Map.keys(@icons)

  def resolve!("hero-" <> name) do
    name = name |> String.replace_suffix("-solid", "") |> String.replace_suffix("-mini", "")
    Map.fetch!(@aliases, name)
  end

  def resolve!("lucide-" <> name), do: resolve!(name)

  def resolve!(name) do
    if Map.has_key?(@icons, name),
      do: name,
      else: raise(ArgumentError, "Unknown Lucide icon: #{inspect(name)}")
  end

  def body!(name), do: Map.fetch!(@icons, name)
end
