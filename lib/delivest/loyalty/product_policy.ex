defmodule Delivest.Loyalty.ProductPolicy do
  @moduledoc "Trusted loyalty policy for catalog reward edits."

  def available?(branch_id), do: Delivest.Loyalty.enabled?(branch_id)
end
