defmodule Delivest.Marketing.SegmentImpact do
  @moduledoc "Current policies affected by a change to an audience or excluded segment."
  import Ecto.Query

  alias Delivest.Marketing.Policy
  alias Delivest.Repo
  alias Delivest.Relations

  def for_segment(segment_id) do
    policies =
      Repo.all(
        from p in Policy,
          where:
            is_nil(p.deleted_at) and p.status in [:active, :initializing, :paused] and
              (p.segment_id == ^segment_id or
                 p.id in subquery(
                   from e in subquery(Relations.link_query(:marketing_policy_excluded_segments)),
                     where: e.segment_id == type(^segment_id, :binary_id),
                     select: e.policy_id
                 )),
          order_by: [asc: p.id],
          select: {p.id, p.name, p.revision, p.status}
      )

    fingerprint =
      policies
      |> :erlang.term_to_binary()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    %{
      policies: Enum.map(policies, fn {id, name, _, _} -> %{id: id, name: name} end),
      fingerprint: fingerprint
    }
  end
end
