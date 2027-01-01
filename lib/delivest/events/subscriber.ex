defmodule Delivest.Events.Subscriber do
  alias Delivest.Events.Event

  @type event :: Event.t()

  @callback key() :: atom()
  @callback events() :: [String.t()]
  @callback handle(event()) :: :ok | {:ok, term()} | {:error, term()} | {:cancel, term()}

  @doc "Prepare an external request while holding the delivery lock. Return {:external, claim}."
  @callback prepare(event()) :: term()
  @callback request(term()) :: term()
  @callback finish(event(), term(), term()) :: term()
  @callback abort(term()) :: term()
  @callback timeout() :: pos_integer()
  @callback queue() :: atom()
  @optional_callbacks prepare: 1, request: 1, finish: 3, abort: 1, timeout: 0, queue: 0

  @doc """
  Optional best-effort UI notification after the delivery transaction commits.
  This callback must not perform business mutations; failures cannot retry the committed delivery.
  """
  @callback after_commit(event()) :: :ok
  @optional_callbacks after_commit: 1
end
