defmodule Delivest.Relations.Context do
  @moduledoc "Context for catalog ownership reads and protected commands."

  @enforce_keys [:repo, :purpose]
  defstruct [:repo, :purpose, :actor, :scope, :proof]

  def service(repo),
    do: %__MODULE__{repo: repo, purpose: :service, actor: :service, scope: :installation}

  def editor(repo, staff, branch_id),
    do: %__MODULE__{repo: repo, purpose: :editor, actor: staff, scope: branch_id}

  def creator(repo, staff, branch_id, target_id, proof),
    do: %__MODULE__{
      repo: repo,
      purpose: :creator,
      actor: staff,
      scope: {branch_id, target_id},
      proof: proof
    }

  def maintenance(repo),
    do: %__MODULE__{repo: repo, purpose: :maintenance, actor: :service, scope: :installation}

  def catalog(repo),
    do: %__MODULE__{repo: repo, purpose: :catalog, actor: :catalog, scope: :installation}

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
