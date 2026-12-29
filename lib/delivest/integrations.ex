defmodule Delivest.Integrations do
  @moduledoc "Integration information exposed to staff presentation."

  alias Delivest.Integrations.Health

  def network?(provider), do: Health.network?(provider)
  def for_network, do: Health.for_network()
  def for_branch(branch_id), do: Health.for_branch(branch_id)
end
