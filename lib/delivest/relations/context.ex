defmodule Delivest.Relations.Context do
  @moduledoc "Trusted context for catalog ownership reads."

  @enforce_keys [:repo, :purpose]
  defstruct [:repo, :purpose, :actor, :scope]

  def service(repo),
    do: %__MODULE__{repo: repo, purpose: :service, actor: :service, scope: :installation}

  def authorize(
        %__MODULE__{repo: repo, purpose: :service, actor: :service, scope: :installation},
        :service
      )
      when is_atom(repo) do
    if Code.ensure_loaded?(repo) and function_exported?(repo, :all, 1) and
         function_exported?(repo, :exists?, 1),
       do: :ok,
       else: {:error, :forbidden}
  end

  def authorize(_, _), do: {:error, :forbidden}
end
