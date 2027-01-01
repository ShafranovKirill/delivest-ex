defmodule Delivest.OrderIntake do
  @moduledoc "A single branch intake decision, with loading separate from calculation."

  alias Delivest.{Franchise, Fulfillment, Gateway, Identity, Intake, Oms}

  @methods [:delivery, :pickup, :dine_in]

  @doc "Load the current branch and franchise settings once for an intake decision."
  def read(branch_id, now \\ DateTime.utc_now(), source \\ :app) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, branch} ->
        franchise = Franchise.get_settings()
        info = branch.info

        schedule_info =
          if info, do: %{info | timezone: info.timezone || franchise.timezone}, else: nil

        route = Gateway.mode(branch)

        {:ok,
         decide(branch, franchise,
           now: now,
           physical_open?:
             if(schedule_info, do: Oms.physical_open?(schedule_info, now), else: nil),
           ordering_open?:
             if(schedule_info, do: Oms.ordering_open?(schedule_info, now), else: nil),
           route: route,
           source: Gateway.source_provider(branch, source, route)
         )}

      error ->
        error
    end
  end

  @doc "Calculate a decision from values already loaded by the caller; performs no reads."
  def decide(branch, franchise, opts) do
    info = Map.get(branch, :info)
    now = Keyword.fetch!(opts, :now)
    intake = if(info && info.intake, do: Intake.status_of(info.intake, now), else: normal())

    maintenance =
      maintenance(
        Map.get(franchise || %{}, :maintenance_enabled),
        info && info.maintenance_enabled
      )

    open? = Keyword.get(opts, :physical_open?)
    ordering_open? = Keyword.get(opts, :ordering_open?, open?)
    route = Keyword.get(opts, :route)
    source = Keyword.get(opts, :source)

    route_reason =
      cond do
        is_map(source) and source.reason -> source.reason
        true -> nil
      end

    fulfillment = if(info, do: info.fulfillment, else: nil)
    enabled_methods = Fulfillment.enabled_settings(fulfillment)

    methods =
      Map.new(@methods, fn method ->
        configured? = method in enabled_methods

        reason =
          cond do
            maintenance.enabled -> :storefront_maintenance
            not configured? -> :fulfillment_unavailable
            intake.mode == :paused -> :branch_paused
            ordering_open? == false -> :branch_closed
            is_nil(ordering_open?) -> :schedule_unknown
            true -> nil
          end

        {method, %{available?: is_nil(reason), reason: reason, configured?: configured?}}
      end)

    %{
      methods: methods,
      intake: intake,
      maintenance: maintenance,
      physical_open?: open?,
      ordering_open?: ordering_open?,
      route: route,
      source_provider: if(is_map(source), do: source.provider, else: nil),
      route_reason: route_reason,
      reasons:
        Enum.flat_map(methods, fn {method, state} ->
          if state.reason, do: [{method, state.reason}], else: []
        end),
      generation: %{
        branch: info && Map.get(info, :updated_at),
        franchise: franchise && Map.get(franchise, :updated_at),
        crm: info && info.crm && Map.get(info.crm, :generation)
      }
    }
  end

  def maintenance(true, _), do: %{enabled: true, reason: :franchise}
  def maintenance(_, true), do: %{enabled: true, reason: :branch}
  def maintenance(_, _), do: %{enabled: false, reason: nil}

  defp normal, do: %{mode: :normal, extra_minutes: 0, until: nil, reason: nil}
end
