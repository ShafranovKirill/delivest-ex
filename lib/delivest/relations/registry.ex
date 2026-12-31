defmodule Delivest.Relations.Registry do
  @moduledoc "Compatibility view of the Relix ownership directory."
  alias Delivest.Relations.{Directory, Ownership}

  def fetch("Branch", to_type) do
    case Enum.find(Ownership.pairs(), &(legacy_type(&1.type) == to_type)) do
      nil ->
        :error

      pair ->
        case Relix.Relations.lookup(Directory, {:ownership, pair.forward}) do
          {:ok, definition} ->
            {:ok,
             %{
               source: "branches",
               source_delete: :keep_on_soft_delete,
               cardinality: definition.cardinality,
               authorization: :all_affected_branches_or_admin_if_unowned,
               target: pair.table,
               target_delete: pair.target_delete,
               notify: pair.effects
             }}

          _ ->
            :error
        end
    end
  end

  def fetch(_, _), do: :error

  def target_type(table) do
    case Enum.find(Ownership.pairs(), &(&1.table == table)) do
      nil -> :error
      pair -> {:ok, legacy_type(pair.type)}
    end
  end

  defp legacy_type(type), do: type |> Atom.to_string() |> String.capitalize()
end
