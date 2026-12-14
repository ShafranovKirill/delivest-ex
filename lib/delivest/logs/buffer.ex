defmodule Delivest.Logs.Buffer do
  use GenServer

  alias Delivest.Logs.{Entry, Handler}
  alias Delivest.Repo

  @handler_id :delivest_db_logs
  @flush_interval :timer.seconds(2)
  @batch_size 200

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def push(entry), do: GenServer.cast(__MODULE__, {:push, entry})

  @doc "Writes the pending batch. A failed batch is discarded and its size is reported."
  @spec flush() :: :ok | {:error, {:write_failed, pos_integer()}}
  def flush, do: GenServer.call(__MODULE__, :flush)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    case register_handler(Keyword.fetch!(opts, :level)) do
      :ok ->
        schedule_flush()
        {:ok, %{entries: [], count: 0}}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_cast({:push, entry}, state) do
    state = %{entries: [entry | state.entries], count: state.count + 1}
    {:noreply, if(state.count >= @batch_size, do: write_pending(state), else: state)}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    {result, state} = write(state)
    {:reply, result, state}
  end

  @impl true
  def handle_info(:flush, state) do
    schedule_flush()
    {:noreply, write_pending(state)}
  end

  @impl true
  def terminate(_reason, state) do
    :logger.remove_handler(@handler_id)
    write(state)
    :ok
  end

  defp register_handler(level) do
    case :logger.add_handler(@handler_id, Handler, %{level: level}) do
      {:error, {:already_exist, @handler_id}} = error ->
        # A killed buffer never ran terminate/2. Reuse only our own handler.
        case :logger.get_handler_config(@handler_id) do
          {:ok, %{module: Handler}} -> :logger.set_handler_config(@handler_id, :level, level)
          _other -> error
        end

      result ->
        result
    end
  end

  defp write(%{entries: []} = state), do: {:ok, state}

  defp write(%{entries: entries, count: count} = state) do
    Repo.insert_all(Entry, Enum.reverse(entries))
    {:ok, %{state | entries: [], count: 0}}
  rescue
    _error ->
      :telemetry.execute([:delivest, :logs, :dropped], %{count: count}, %{reason: :write_failed})
      {{:error, {:write_failed, count}}, %{state | entries: [], count: 0}}
  end

  defp write_pending(state) do
    {_result, state} = write(state)
    state
  end

  defp schedule_flush, do: Process.send_after(self(), :flush, @flush_interval)
end
