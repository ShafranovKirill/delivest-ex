defmodule Delivest.MaintenanceTask do
  @moduledoc """
  Marks a trusted CLI or release operation with its fixed service subject and scope.

  The scope is bound to the calling module at compile time. No request parameter or
  task argument can select a different scope. The marker is process local and is
  restored even when an operation raises.
  """

  @entrypoints %{
    Mix.Tasks.Admin.Inventory => :admin_inventory,
    Mix.Tasks.Api.Check => :api_check,
    Mix.Tasks.Api.Export => :api_export,
    Mix.Tasks.Delivest.CreateAdmin => :create_admin,
    Mix.Tasks.Delivest.CreateMenu => :create_menu,
    Mix.Tasks.Delivest.CrmCommands => :crm_commands,
    Mix.Tasks.Delivest.Events => :events,
    Mix.Tasks.Delivest.SeedBranch => :seed_branch,
    Mix.Tasks.Delivest.SeedCatalog => :seed_catalog,
    Mix.Tasks.Delivest.SeedRoles => :seed_roles,
    Mix.Tasks.Delivest.SeedStocks => :seed_stocks,
    Mix.Tasks.Delivest.StorageDelete => :storage_delete,
    Mix.Tasks.Delivest.StorageSetup => :storage_setup
  }

  @release_operations ~w(migrate export_mobile_registry rollback configure_feature
    preview_feature_disable create_admin seed_roles storage_setup setup setup_managed
    check_managed_storage)a
  @release Application.compile_env!(:delivest, :maintenance_release)

  @context_key {__MODULE__, :context}

  defmacro scoped(scope, do: operation) do
    caller = __CALLER__.module

    allowed =
      case {caller, __CALLER__.function} do
        {@release, {function, _arity}} when function in @release_operations ->
          String.to_atom("release_#{function}")

        {module, {:run, 1}} ->
          Map.fetch!(@entrypoints, module)

        _ ->
          raise ArgumentError, "unregistered maintenance entrypoint #{inspect(caller)}"
      end

    unless allowed == scope do
      raise ArgumentError, "maintenance scope is not registered for #{inspect(caller)}"
    end

    quote do
      previous = Process.get({Delivest.MaintenanceTask, :context})
      context = %{actor: "maintenance:#{unquote(scope)}", scope: unquote(scope)}
      Process.put({Delivest.MaintenanceTask, :context}, context)

      try do
        IO.puts(:stderr, "maintenance actor=#{context.actor} scope=#{context.scope}")
        unquote(operation)
      after
        if previous,
          do: Process.put({Delivest.MaintenanceTask, :context}, previous),
          else: Process.delete({Delivest.MaintenanceTask, :context})
      end
    end
  end

  def current, do: Process.get(@context_key)

  @doc "Rejects calls outside the exact maintenance operation."
  def require_scope!(scope) when is_atom(scope) do
    if current() == %{scope: scope, actor: "maintenance:#{scope}"},
      do: :ok,
      else: raise(ArgumentError, "maintenance operation is required")
  end
end
