defmodule Delivest.QueueMetrics do
  @moduledoc "Oban queue depth and eligible backlog measurements."
  import Ecto.Query
  alias Delivest.Repo

  @oban_states ~w(available scheduled executing retryable completed cancelled discarded)

  @doc """
  Reports Oban queue depth for the dashboard.

  Runs from the telemetry poller, so the value is a snapshot that the dashboard
  shows as the current queue depth rather than a growing sum.
  """
  def oban_queues do
    queues = configured_queues()

    counts =
      Oban.Job
      |> where([j], j.queue in ^queues)
      |> group_by([j], [j.queue, j.state])
      |> select([j], {{j.queue, j.state}, count(j.id)})
      |> Repo.all()
      |> Map.new()

    for queue <- queues, state <- @oban_states do
      :telemetry.execute(
        [:delivest, :oban, :queue],
        %{count: Map.get(counts, {queue, state}, 0)},
        %{queue: queue, state: state}
      )
    end
  end

  def oban_backlog do
    queues = configured_queues()

    now = DateTime.utc_now()

    counts =
      Oban.Job
      |> where([j], j.queue in ^queues and j.state in ["available", "scheduled", "retryable"])
      |> where([j], j.scheduled_at <= ^now)
      |> group_by([j], j.queue)
      |> select([j], {j.queue, count(j.id), min(j.scheduled_at)})
      |> Repo.all()
      |> Map.new(fn {queue, count, oldest} -> {queue, {count, oldest}} end)

    Enum.each(queues, fn queue ->
      {count, oldest} = Map.get(counts, queue, {0, nil})
      age = if oldest, do: max(DateTime.diff(now, oldest, :second), 0), else: 0

      :telemetry.execute(
        [:delivest, :oban, :backlog],
        %{count: count, oldest_age_seconds: age},
        %{queue: queue}
      )
    end)
  end

  defp configured_queues do
    :delivest
    |> Application.fetch_env!(Oban)
    |> Keyword.fetch!(:queues)
    |> Keyword.keys()
    |> Enum.map(&to_string/1)
  end
end
