defmodule Delivest.RecoveryPage do
  @moduledoc false

  import Ecto.Query, only: [limit: 2]
  alias Delivest.Repo

  @size 100

  def fetch(query, cursor) do
    {entries, extra} = query |> limit(^(@size + 1)) |> Repo.all() |> Enum.split(@size)
    %{entries: entries, next_cursor: if(extra != [], do: cursor.(List.last(entries)))}
  end
end
