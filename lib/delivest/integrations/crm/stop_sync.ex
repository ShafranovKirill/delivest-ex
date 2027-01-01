defmodule Delivest.Integrations.Crm.StopSync do
  import Ecto.Query, only: [from: 2]

  alias Delivest.Identity
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm
  alias Delivest.Integrations.Availability
  alias Delivest.Integrations.Crm.{BranchSettings, Registry}
  alias Delivest.Integrations.Journal
  alias Delivest.Net.ProductCrmIds
  alias Delivest.Repo

  @cache :crm_cache

  @doc "Trusted scheduled sync. Staff callers must use sync/2."
  def sync(branch_id) do
    do_sync(branch_id, Crm.get_branch_settings(branch_id).generation, nil)
  end

  def sync_generation(branch_id, generation), do: do_sync(branch_id, generation, nil)

  defp do_sync(branch_id, generation, staff) do
    case branch_id |> Crm.get_branch_settings() |> source() do
      {:ok, provider, module, settings} ->
        Journal.scope([branch_id: branch_id], fn ->
          fetch(branch_id, provider, module, settings, generation, staff)
        end)

      :none ->
        clear_if_disabled(branch_id, generation, staff)
    end
  end

  def sync(staff, branch_id) do
    with :ok <- Identity.authorize_fresh(staff, "integrations.update", branch_id),
         do: do_sync(branch_id, Crm.get_branch_settings(branch_id).generation, staff)
  end

  def interval_ms(branch_id) do
    with {:ok, _provider, module, settings} <- branch_id |> Crm.get_branch_settings() |> source(),
         {_key, interval} <- module.rate_limit(settings) do
      interval
    else
      _ -> 0
    end
  end

  def last(branch_id), do: Cachex.get!(@cache, {:stops, branch_id})

  @doc "Remove only Frontpad stops when its synchronization is switched off."
  def clear_frontpad(branch_id) do
    with {:ok, _changed?} <- Delivest.Net.replace_external_stops(branch_id, :frontpad, []) do
      defer_cache(branch_id, :clear)

      :ok
    end
  end

  defp forget_frontpad(branch_id) do
    Cachex.del(@cache, {:stops, branch_id})
    :ok
  catch
    :exit, _reason -> :ok
  end

  defp source(crm) do
    with provider when not is_nil(provider) <- BranchSettings.active_provider(crm),
         {:ok, module} <- Registry.fetch(provider),
         true <- function_exported?(module, :fetch_stops, 1),
         settings = Map.get(crm, provider),
         true <- module.stops_enabled?(settings) do
      {:ok, provider, module, settings}
    else
      _ -> :none
    end
  end

  defp fetch(branch_id, provider, module, settings, generation, staff) do
    request_id = next_request_id(provider)

    with {:ok, external_ids} <- module.fetch_stops(settings) do
      Repo.transaction(fn ->
        info = lock_settings(branch_id, provider)

        with :ok <- authorize_staff(staff, branch_id),
             :ok <- current_source(branch_id, provider, settings, generation),
             :ok <- check_freshness(info, request_id),
             {:ok, result} <- apply_snapshot(branch_id, provider, external_ids) do
          record_applied_request(info, request_id)
          remember(branch_id, result)
        else
          {:ok, status} when status in [:disabled, :superseded] -> {:ok, status}
          error -> Repo.rollback(error)
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, result} -> result
      end
    end
  end

  # Assign a request ID before HTTP. Only a committed, valid stop list advances the
  # branch's last applied request, even if it matches the previous list.
  defp next_request_id(:frontpad) do
    %{rows: [[id]]} = Repo.query!("SELECT nextval('frontpad_stop_request_seq')")
    id
  end

  defp next_request_id(_provider), do: nil

  defp lock_settings(branch_id, :frontpad) do
    Repo.one(from(i in BranchInfo, where: i.branch_id == ^branch_id, lock: "FOR NO KEY UPDATE"))
  end

  defp lock_settings(branch_id, _provider) do
    Repo.one(from(i in BranchInfo, where: i.branch_id == ^branch_id, lock: "FOR SHARE"))
  end

  defp check_freshness(%BranchInfo{frontpad_stop_request_id: applied}, request_id)
       when is_integer(applied) and is_integer(request_id) and applied >= request_id,
       do: {:ok, :superseded}

  defp check_freshness(_info, _request_id), do: :ok

  defp apply_snapshot(branch_id, provider, external_ids) do
    index = ProductCrmIds.by_external_id(branch_id, provider)
    {linked, unlinked} = Enum.split_with(external_ids, &Map.has_key?(index, &1))

    with {:ok, _changed?} <-
           Delivest.Net.replace_external_stops(
             branch_id,
             provider,
             Enum.map(linked, &Map.fetch!(index, &1))
           ) do
      {:ok,
       %{
         provider: provider,
         stopped: length(linked),
         unlinked: unlinked,
         synced_at: DateTime.utc_now()
       }}
    end
  end

  defp record_applied_request(_info, nil), do: :ok

  defp record_applied_request(info, request_id) do
    Repo.update_all(from(i in BranchInfo, where: i.id == ^info.id),
      set: [frontpad_stop_request_id: request_id]
    )
  end

  defp current_source(branch_id, :frontpad, settings, generation) do
    current = Crm.get_branch_settings(branch_id)

    cond do
      BranchSettings.active_provider(current) != :frontpad or
          not Delivest.Integrations.Frontpad.stops_enabled?(current.frontpad) ->
        with :ok <- clear_frontpad(branch_id), do: {:ok, :disabled}

      current.frontpad != settings or current.generation != generation ->
        {:error, :settings_changed}

      true ->
        :ok
    end
  end

  defp current_source(branch_id, provider, settings, generation) do
    current = Crm.get_branch_settings(branch_id)

    if current.generation == generation and
         BranchSettings.active_provider(current) == provider and
         Map.get(current, provider) == settings and
         Availability.crm_allowed?(branch_id, provider, :stops, generation),
       do: :ok,
       else: {:error, :settings_changed}
  end

  defp clear(branch_id) do
    Enum.each(Registry.keys(), fn provider ->
      case Delivest.Net.replace_external_stops(branch_id, provider, []) do
        {:ok, _changed?} -> :ok
        error -> Repo.rollback(error)
      end
    end)

    defer_cache(branch_id, :clear)
    {:ok, :disabled}
  end

  defp clear_if_disabled(branch_id, generation, staff) do
    Repo.transaction(fn ->
      Repo.one(from(i in BranchInfo, where: i.branch_id == ^branch_id, lock: "FOR SHARE"))
      if authorize_staff(staff, branch_id) != :ok, do: Repo.rollback({:error, :forbidden})
      current = Crm.get_branch_settings(branch_id)

      if current.generation == generation and source(current) == :none,
        do: clear(branch_id),
        else: Repo.rollback({:error, :settings_changed})
    end)
    |> case do
      {:ok, result} -> result
      {:error, result} -> result
    end
  end

  defp remember(branch_id, result) do
    defer_cache(branch_id, {:remember, result})
    {:ok, result}
  end

  defp authorize_staff(nil, _branch_id), do: :ok

  defp authorize_staff(staff, branch_id),
    do: Identity.authorize_fresh(staff, "integrations.update", branch_id)

  defp defer_cache(branch_id, action) do
    Repo.after_commit(
      {:crm_stops_cache, branch_id},
      action,
      fn _previous, latest -> latest end,
      fn
        :clear -> forget_frontpad(branch_id)
        {:remember, result} -> Cachex.put(@cache, {:stops, branch_id}, result)
      end
    )
  end
end
