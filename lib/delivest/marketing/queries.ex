defmodule Delivest.Marketing.Queries do
  @moduledoc "Staff policy reads and audience exclusion queries."
  import Ecto.Query

  alias Delivest.{Features, Identity, Repo, Segments}
  alias Delivest.Identity.{Branch, Client, Staff}
  alias Delivest.Marketing.Policy
  alias Delivest.Oms.Order
  alias Delivest.Relations
  alias Delivest.Segments.Segment

  def list(%Staff{} = staff, opts \\ []) do
    if Identity.can?(staff, "marketing.read") and
         Features.enabled?("marketing_policies", :franchise) do
      with {:ok, cursor} <- list_cursor(Keyword.get(opts, :after)),
           limit when is_integer(limit) and limit > 0 and limit <= 50 <-
             Keyword.get(opts, :limit, 50),
           deleted when deleted in [nil, :only] <- Keyword.get(opts, :deleted) do
        allowed =
          Repo.all(from b in Branch, where: is_nil(b.deleted_at), select: b.id)
          |> Enum.filter(
            &(Identity.authorize(staff, "marketing.read", &1) == :ok and
                Features.enabled?("marketing_policies", {:branch, &1}))
          )

        links =
          from b in subquery(Relations.link_query(:marketing_policy_branches)),
            where: b.policy_id == parent_as(:policy).id,
            select: 1

        hidden =
          from b in subquery(Relations.link_query(:marketing_policy_branches)),
            where: b.policy_id == parent_as(:policy).id and b.branch_id not in ^allowed,
            select: 1

        policies =
          Policy
          |> from(as: :policy)
          |> where([p], p.id > ^cursor)
          |> where([p], is_nil(p.deleted_at) == ^(deleted != :only))
          |> where(
            [p],
            (p.scope == :franchise and ^Identity.can?(staff, "marketing.network")) or
              (p.scope == :branches and exists(links) and not exists(hidden))
          )
          |> order_by([p], asc: p.id)
          |> limit(^limit)
          |> Repo.all()
          |> preload_branches()

        {:ok, policies}
      else
        _ -> {:error, :invalid_cursor}
      end
    else
      {:error, :forbidden}
    end
  end

  defp list_cursor(nil), do: {:ok, "00000000-0000-0000-0000-000000000000"}
  defp list_cursor(id), do: Ecto.UUID.cast(id)

  def get(%Staff{} = staff, id) do
    with true <-
           Identity.can?(staff, "marketing.read") and
             Features.enabled?("marketing_policies", :franchise),
         {:ok, uuid} <- Ecto.UUID.cast(id),
         %Policy{} = policy <-
           Repo.get(Policy, uuid) |> Repo.preload([:segment, :promotion]) |> preload_branches(),
         true <- visible?(staff, policy) do
      {:ok, policy}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Load policy branches for a bounded page in one query."
  def preload_branches(nil), do: nil

  def preload_branches(%Policy{} = policy),
    do: policy |> List.wrap() |> preload_branches() |> hd()

  def preload_branches([]), do: []

  def preload_branches(policies) when is_list(policies) do
    ids = Enum.map(policies, & &1.id)

    grouped =
      Repo.all(
        from b in Branch,
          join: link in subquery(Relations.link_query(:marketing_policy_branches)),
          on: link.branch_id == b.id,
          where: link.policy_id in ^ids,
          select: {link.policy_id, b}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.map(policies, &%{&1 | branches: Map.get(grouped, &1.id, [])})
  end

  def exclusions(%Staff{} = staff, id) do
    with {:ok, policy} <- get(staff, id),
         {:ok, audience} <- Segments.get(staff, policy.segment_id) do
      client_ids =
        Repo.all(
          from e in subquery(Relations.link_query(:marketing_policy_excluded_clients)),
            where: e.policy_id == type(^policy.id, :binary_id),
            order_by: e.client_id,
            select: type(e.client_id, :binary_id)
        )

      segment_ids =
        Repo.all(
          from e in subquery(Relations.link_query(:marketing_policy_excluded_segments)),
            where: e.policy_id == type(^policy.id, :binary_id),
            order_by: e.segment_id,
            select: type(e.segment_id, :binary_id)
        )

      clients =
        client_exclusion_query(audience)
        |> where([c], c.id in ^client_ids)
        |> Repo.all()

      segments =
        segment_exclusion_query(staff, audience)
        |> where([s], s.id in ^segment_ids)
        |> Repo.all()

      {:ok,
       %{
         client_ids: client_ids,
         segment_ids: segment_ids,
         clients: clients,
         segments: segments
       }}
    end
  end

  def search_exclusion_segments(%Staff{} = staff, audience_id, term)
      when is_binary(term) and byte_size(term) <= 100 do
    with true <-
           Identity.can?(staff, "marketing.manage") and
             Features.enabled?("marketing_policies", :franchise) and
             String.length(String.trim(term)) >= 2,
         {:ok, audience} <- Segments.get(staff, audience_id) do
      escaped =
        term
        |> String.replace("\\", "\\\\")
        |> String.replace("%", "\\%")
        |> String.replace("_", "\\_")

      {:ok,
       segment_exclusion_query(staff, audience)
       |> where([s], ilike(s.name, ^"%#{escaped}%"))
       |> order_by([s], asc: s.name, asc: s.id)
       |> limit(20)
       |> Repo.all()}
    else
      _ -> {:error, :invalid_search}
    end
  end

  def search_exclusion_segments(_, _, _), do: {:error, :invalid_search}

  defp client_exclusion_query(audience) do
    query = from c in Client, as: :client, select: %{id: c.id, name: c.name, phone: c.phone}

    if audience.scope == :branches do
      ids = Enum.map(audience.branches, & &1.id)

      where(
        query,
        [c],
        exists(
          from o in Order,
            where:
              o.client_id == parent_as(:client).id and o.branch_id in ^ids and
                is_nil(o.deleted_at)
        )
      )
    else
      query
    end
  end

  defp segment_exclusion_query(staff, audience) do
    query =
      from s in Segment,
        as: :segment,
        where: s.scope == ^audience.scope,
        select: %{id: s.id, name: s.name}

    if audience.scope == :branches do
      allowed =
        audience.branches
        |> Enum.map(& &1.id)
        |> Enum.filter(&Features.enabled?("segments", {:branch, &1}))

      links =
        from b in subquery(Relations.link_query(:segment_branches)),
          where: b.segment_id == parent_as(:segment).id,
          select: 1

      hidden =
        from b in subquery(Relations.link_query(:segment_branches)),
          where: b.segment_id == parent_as(:segment).id and b.branch_id not in ^allowed,
          select: 1

      where(query, [s], exists(links) and not exists(hidden))
    else
      if Identity.can?(staff, "segments.network"), do: query, else: where(query, [s], false)
    end
  end

  defp visible?(staff, policy) do
    if policy.scope == :franchise do
      Identity.can?(staff, "marketing.network")
    else
      policy.branches != [] and
        Enum.all?(
          policy.branches,
          &(Identity.authorize(staff, "marketing.read", &1.id) == :ok and
              Features.enabled?("marketing_policies", {:branch, &1.id}))
        )
    end
  end
end
