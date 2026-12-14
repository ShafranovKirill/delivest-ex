defmodule Delivest.Background.Handler do
  @moduledoc """
  A calculation run against the feature generation and schedule owner recorded by the runner.
  """

  @type scope :: :franchise | {:branch, Ecto.UUID.t()}
  @type generation :: %{franchise: non_neg_integer(), branch: non_neg_integer() | nil}
  @type context :: %{
          feature: String.t(),
          scope: scope(),
          generation: generation(),
          schedule_id: pos_integer(),
          job_id: pos_integer()
        }

  @doc """
  Return `:ok` to complete the run, `{:snooze, seconds}` to keep its owner and
  defer it, or `{:error, :disabled}` when the generation or owner is no longer
  current. Other errors and exceptions are recorded and retried by Oban.
  """
  @callback perform(scope(), context()) :: :ok | {:snooze, pos_integer()} | {:error, term()}

  @doc "Clean up when the feature is disabled for this scope."
  @callback on_disable(scope()) :: :ok

  @optional_callbacks on_disable: 1
end
