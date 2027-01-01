defmodule Delivest.Notifications.SourceRegistry do
  @moduledoc "Trusted source callbacks for currentness checks."

  @sources Application.compile_env!(:delivest, :notification_sources)

  def known?(type), do: Map.has_key?(@sources, type)

  def feature_disabled(feature, scope) do
    if Enum.any?(@sources, fn {_type, {_module, source_feature}} -> source_feature == feature end),
      do: Delivest.Notifications.Dispatch.on_source_disable(scope)

    :ok
  end

  def descriptor(type, source_id, client_id) do
    with {:ok, {module, feature}} <- Map.fetch(@sources, type),
         {:ok, scope, source_generation} <- module.notification_scope(source_id, client_id),
         {:ok, scope_key} <- Delivest.Features.scope_key(scope) do
      {:ok,
       %{feature: feature, scope: scope, scope_key: scope_key, generation: source_generation}}
    else
      _ -> {:error, :invalid_source}
    end
  end

  def current?(type, source_id, client_id, phase) when phase in [:send, :show] do
    case Map.fetch(@sources, type) do
      {:ok, {module, _feature}} -> module.notification_current?(source_id, client_id, phase)
      :error -> false
    end
  end

  def current?(_, _, _, _), do: false

  def filter_current(notices, phase) when phase in [:send, :show] do
    current_by_owner =
      notices
      |> Enum.group_by(&{&1.source_type, &1.client_id})
      |> Map.new(fn {{type, client_id} = owner, group} ->
        ids = Enum.map(group, & &1.source_id)

        current =
          case Map.fetch(@sources, type) do
            {:ok, {module, _feature}} when is_atom(module) ->
              if phase == :show and Code.ensure_loaded?(module) and
                   function_exported?(module, :notification_current_many?, 3) do
                module.notification_current_many?(ids, client_id, phase)
              else
                MapSet.new(
                  Enum.filter(ids, &module.notification_current?(&1, client_id, phase))
                )
              end

            :error ->
              MapSet.new()
          end

        {owner, current}
      end)

    Enum.filter(notices, fn notice ->
      MapSet.member?(
        Map.fetch!(current_by_owner, {notice.source_type, notice.client_id}),
        notice.source_id
      )
    end)
  end
end
