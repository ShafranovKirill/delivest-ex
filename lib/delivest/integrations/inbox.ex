defmodule Delivest.Integrations.Inbox do
  import Ecto.Query

  alias Delivest.Integrations.Inbox.{Message, Worker}
  alias Delivest.Integrations.Journal.Mask
  alias Delivest.Repo

  @handlers %{
    "frontpad" => Delivest.Integrations.Frontpad.Webhook,
    "iiko" => Delivest.Integrations.Iiko.Webhook,
    "yookassa" => Delivest.Integrations.Yookassa.Webhook
  }

  def handler(provider) do
    case Map.fetch(@handlers, to_string(provider)) do
      {:ok, module} -> {:ok, module}
      :error -> {:error, :unknown_provider}
    end
  end

  def accept(provider, event_id, branch_id, payload) do
    row = %{
      id: Ecto.UUID.generate(version: 7),
      provider: to_string(provider),
      event_id: to_string(event_id),
      branch_id: branch_id,
      payload: payload,
      status: :pending,
      inserted_at: DateTime.utc_now()
    }

    Repo.transaction(fn ->
      case insert(row) do
        :inserted -> enqueue(row.id)
        :duplicate -> :duplicate
      end
    end)
  end

  defp insert(row) do
    if row.provider == "frontpad" and scoped_duplicate?(row),
      do: :duplicate,
      else: insert_original(row)
  end

  defp insert_original(row) do
    case Repo.insert_all(Message, [row],
           on_conflict: :nothing,
           conflict_target: [:provider, :event_id]
         ) do
      {1, _rows} ->
        :inserted

      {0, _rows} ->
        existing_branch = branch_for(row.provider, row.event_id)

        cond do
          existing_branch == row.branch_id -> :duplicate
          row.provider == "frontpad" -> insert_scoped(row)
          true -> Repo.rollback(:inbox_branch_conflict)
        end
    end
  end

  defp scoped_duplicate?(row) do
    case branch_for(row.provider, scoped_id(row)) do
      nil -> false
      branch_id when branch_id == row.branch_id -> true
      _ -> Repo.rollback(:inbox_branch_conflict)
    end
  end

  # Older Frontpad messages retain their original key. A second branch with the
  # same branch-local order number gets a bounded, deterministic fallback key.
  defp insert_scoped(row) do
    scoped = %{row | event_id: scoped_id(row)}

    case Repo.insert_all(Message, [scoped],
           on_conflict: :nothing,
           conflict_target: [:provider, :event_id]
         ) do
      {1, _rows} ->
        :inserted

      {0, _rows} ->
        case branch_for(scoped.provider, scoped.event_id) do
          branch_id when branch_id == row.branch_id -> :duplicate
          _ -> Repo.rollback(:inbox_branch_conflict)
        end
    end
  end

  defp scoped_id(row) do
    digest = :crypto.hash(:sha256, row.event_id) |> Base.encode16(case: :lower)
    "branch:#{row.branch_id}:#{digest}"
  end

  defp branch_for(provider, event_id) do
    Message
    |> where([m], m.provider == ^provider and m.event_id == ^event_id)
    |> select([m], m.branch_id)
    |> Repo.one()
  end

  def processed(%Message{} = message),
    do: change(message, status: :processed, error: nil, processed_at: DateTime.utc_now())

  def retrying(%Message{} = message, reason),
    do: change(message, error: inspect(Mask.reason(reason)))

  def failed(%Message{} = message, reason),
    do: change(message, status: :failed, error: inspect(Mask.reason(reason)))

  def list(provider, opts \\ []) do
    Message
    |> where([m], m.provider == ^to_string(provider))
    |> by_status(Keyword.get(opts, :status))
    |> order_by([m], desc: m.id)
    |> limit(^Keyword.get(opts, :limit, 50))
    |> Repo.all()
  end

  def prune(days) do
    cutoff = DateTime.add(DateTime.utc_now(), -days, :day)

    {count, _} =
      Message
      |> where([m], m.status != :pending and m.inserted_at < ^cutoff)
      |> Repo.delete_all()

    count
  end

  defp enqueue(id) do
    case %{id: id} |> Worker.new() |> Oban.insert() do
      {:ok, _job} -> :accepted
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp change(message, changes), do: message |> Ecto.Changeset.change(changes) |> Repo.update()

  defp by_status(query, nil), do: query
  defp by_status(query, status), do: where(query, [m], m.status == ^status)
end
