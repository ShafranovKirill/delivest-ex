defmodule Delivest.Logs.BufferTest do
  use Delivest.DataCase, async: false

  require Logger

  alias Delivest.Logs.{Buffer, Entry}

  @handler_id :delivest_db_logs
  @drop_event [:delivest, :logs, :dropped]

  test "application logs are written to the database" do
    pid = start_supervised!({Buffer, level: :warning})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    Logger.error("buffer test failure")
    assert :ok = Buffer.flush()

    assert [%Entry{level: "error", message: "buffer test failure"}] = Repo.all(Entry)
  end

  test "http request logs stay out of the database" do
    pid = start_supervised!({Buffer, level: :info})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    :logger.log(:info, "GET /client/cart", %{mfa: {Phoenix.Logger, :phoenix_endpoint_start, 4}})
    Logger.warning("kept")
    assert :ok = Buffer.flush()

    assert [%Entry{message: "kept"}] = Repo.all(Entry)
  end

  test "a supervisor restarts a killed buffer with the existing logger handler" do
    supervisor =
      start_supervised!(%{
        id: :buffer_supervisor,
        start:
          {Supervisor, :start_link, [[{Buffer, level: :emergency}], [strategy: :one_for_one]]},
        type: :supervisor
      })

    [{Buffer, old_pid, :worker, _modules}] = Supervisor.which_children(supervisor)
    monitor = Process.monitor(old_pid)
    Process.exit(old_pid, :kill)

    assert_receive {:DOWN, ^monitor, :process, ^old_pid, :killed}
    new_pid = replacement_pid(supervisor, old_pid)
    assert is_pid(new_pid)
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), new_pid)

    Logger.emergency("written once after restart")
    assert :ok = Buffer.flush()
    assert [%Entry{message: "written once after restart"}] = Repo.all(Entry)
  end

  test "a normal stop writes the pending batch and removes the handler before a fresh start" do
    pid = start_supervised!({Buffer, level: :warning})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    Logger.warning("written on shutdown")
    _ = :sys.get_state(pid)
    stop_supervised!(Buffer)

    assert {:error, {:not_found, @handler_id}} = :logger.get_handler_config(@handler_id)
    assert [%Entry{message: "written on shutdown"}] = Repo.all(Entry)

    restarted_pid = start_supervised!({Buffer, level: :error})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), restarted_pid)

    assert {:ok, %{level: :error}} = :logger.get_handler_config(@handler_id)
    Logger.error("written after a normal stop")
    assert :ok = Buffer.flush()

    assert Repo.aggregate(Entry, :count) == 2
  end

  test "a rejected database batch reports its size once and the buffer accepts later writes" do
    id = {__MODULE__, self()}
    :ok = :telemetry.attach(id, @drop_event, &__MODULE__.report_drop/4, self())
    on_exit(fn -> :telemetry.detach(id) end)

    pid = start_supervised!({Buffer, level: :warning})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    Logger.warning("valid row in a rejected batch")

    Buffer.push(%{
      level: "warning",
      message: nil,
      source: nil,
      metadata: %{},
      inserted_at: DateTime.utc_now()
    })

    assert {:error, {:write_failed, 2}} = Buffer.flush()
    assert_receive {:dropped, %{count: 2}, %{reason: :write_failed}}
    assert :ok = Buffer.flush()
    refute_received {:dropped, _, _}
    assert Repo.all(Entry) == []

    Logger.warning("written after database rejection")
    assert :ok = Buffer.flush()
    assert [%Entry{message: "written after database rejection"}] = Repo.all(Entry)
  end

  def report_drop(_event, measurements, metadata, pid) do
    Logger.warning("log loss observed by telemetry")
    send(pid, {:dropped, measurements, metadata})
  end

  defp replacement_pid(supervisor, old_pid, attempts \\ 100)

  defp replacement_pid(_supervisor, _old_pid, 0), do: flunk("log buffer did not restart")

  defp replacement_pid(supervisor, old_pid, attempts) do
    case Supervisor.which_children(supervisor) do
      [{Buffer, pid, :worker, _modules}] when is_pid(pid) and pid != old_pid ->
        pid

      _children ->
        receive do
        after
          10 -> replacement_pid(supervisor, old_pid, attempts - 1)
        end
    end
  end
end
