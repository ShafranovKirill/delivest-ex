defmodule Delivest.CompletionLock do
  @moduledoc "Serializes order completion with an inactivity reward for the same client."

  alias Delivest.Repo

  def lock(client_id) when is_binary(client_id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 17))", [
      "marketing-client:" <> client_id
    ])

    :ok
  end

  def lock(_), do: :ok
end
