defmodule Delivest.Repo do
  require Logger

  use Ecto.Repo,
    otp_app: :delivest,
    adapter: Ecto.Adapters.Postgres

  @after_commit {__MODULE__, :after_commit}
  @transaction_depth {__MODULE__, :transaction_depth}
  @multi_depth {__MODULE__, :multi_depth}

  defoverridable transact: 2

  def transact(fun_or_multi, opts) do
    depth = Process.get(@transaction_depth, 0)
    multi_depth = Process.get(@multi_depth, 0)
    prior = Process.get(@after_commit, %{})
    Process.put(@transaction_depth, depth + 1)
    if match?(%Ecto.Multi{}, fun_or_multi), do: Process.put(@multi_depth, multi_depth + 1)

    {result, callbacks} =
      try do
        result = super(fun_or_multi, opts)
        callbacks = Process.get(@after_commit, %{})
        if not match?({:ok, _}, result), do: Process.put(@after_commit, prior)
        {result, callbacks}
      rescue
        error ->
          Process.put(@after_commit, prior)
          reraise error, __STACKTRACE__
      catch
        kind, reason ->
          Process.put(@after_commit, prior)
          :erlang.raise(kind, reason, __STACKTRACE__)
      after
        Process.put(@transaction_depth, depth)
        Process.put(@multi_depth, multi_depth)
        if depth == 0, do: Process.delete(@after_commit)
      end

    if match?({:ok, _}, result) and depth == 0 do
      Enum.each(callbacks, fn {_, {value, callback}} ->
        try do
          callback.(value)
        rescue
          error -> Logger.error("after commit callback failed: #{Exception.message(error)}")
        end
      end)
    end

    result
  end

  def in_multi?, do: Process.get(@multi_depth, 0) > 0

  def after_commit(key, value, merge, callback)
      when is_function(merge, 2) and is_function(callback, 1) do
    if Process.get(@transaction_depth, 0) == 0 do
      callback.(value)
    else
      pending = Process.get(@after_commit, %{})

      pending =
        Map.update(pending, key, {value, callback}, fn {old, stored_callback} ->
          {merge.(old, value), stored_callback}
        end)

      Process.put(@after_commit, pending)
    end

    :ok
  end
end
