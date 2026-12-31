defmodule Delivest.Relations.Reads do
  @moduledoc "Complete typed ownership reads through the Relix directory."

  alias Delivest.Relations.{Context, Directory}
  alias Relix.Relations
  alias Relix.Relations.Sets

  def grouped(repo, key, ids), do: load(repo, key, :grouped, ids)
  def union(repo, key, ids), do: load(repo, key, :union, ids)

  def exists(repo, key, source_id, target_id) do
    ctx = Context.service(repo)

    with :ok <- Context.authorize(ctx, :service),
         {:ok, q} <- Relations.lookup(Directory, key),
         {:ok, _} <- Relations.operation(q, :exists),
         {:ok, source} <- Relations.reference(Directory, q.from, {q.from, source_id}),
         {:ok, target} <- Relations.reference(Directory, q.to, {q.to, target_id}),
         {:ok, %{value: value}} <-
           Directory.exists?(ctx, %{key: key, scope: :installation}, source, target) do
      {:ok, value}
    end
  end

  defp load(repo, key, action, ids) when is_list(ids) do
    ctx = Context.service(repo)

    with :ok <- Context.authorize(ctx, :service),
         {:ok, q} <- Relations.lookup(Directory, key),
         {:ok, _} <- Relations.operation(q, action),
         {:ok, refs} <- normalize(q.from, ids) do
      Sets.load(Directory, ctx, key, action, refs)
    end
  end

  defp load(_, _, _, _), do: {:error, :invalid_input}

  defp normalize(type, ids) do
    result =
      Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, refs} ->
        case Relations.reference(Directory, type, {type, id}) do
          {:ok, ref} -> {:cont, {:ok, [ref | refs]}}
          error -> {:halt, error}
        end
      end)

    case result do
      {:ok, refs} -> {:ok, Enum.reverse(refs)}
      error -> error
    end
  end
end
