defmodule Delivest.Segments.PolicyImpact do
  @moduledoc """
  Registered policy impact query for segment edits. The application assembly supplies
  the policy owner; Segments does not depend on its implementation.
  """

  @callback for_segment(Ecto.UUID.t()) :: map()

  def for_segment(segment_id) do
    :delivest
    |> Application.fetch_env!(:segments_policy_impact)
    |> apply(:for_segment, [segment_id])
  end
end
