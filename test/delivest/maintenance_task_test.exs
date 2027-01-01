defmodule Delivest.MaintenanceTaskTest do
  use ExUnit.Case, async: true

  require Delivest.MaintenanceTask

  test "unregistered caller cannot request a scope" do
    caller = %{__ENV__ | module: __MODULE__, function: {:run, 1}}

    assert_raise KeyError, fn ->
      Macro.expand(quote(do: Delivest.MaintenanceTask.scoped(nil, do: :ok)), caller)
    end
  end

  test "registered task cannot request another operation's scope" do
    caller = %{__ENV__ | module: Mix.Tasks.Delivest.SeedBranch, function: {:run, 1}}

    assert_raise ArgumentError, fn ->
      Macro.expand(quote(do: Delivest.MaintenanceTask.scoped(:storage_delete, do: :ok)), caller)
    end
  end

  test "release operation is bound to its function" do
    caller = %{__ENV__ | module: Delivest.Release, function: {:migrate, 0}}

    assert_raise ArgumentError, fn ->
      Macro.expand(quote(do: Delivest.MaintenanceTask.scoped(:release_setup, do: :ok)), caller)
    end
  end

  test "example seed rejects direct calls before any write" do
    for operation <- [:seed_branch, :seed_catalog, :seed_stocks] do
      assert_raise ArgumentError, "maintenance operation is required", fn ->
        apply(Delivest.ExampleSeed, operation, [])
      end
    end
  end

  test "example seed rejects a different task scope" do
    Process.put({Delivest.MaintenanceTask, :context}, %{
      actor: "maintenance:seed_branch",
      scope: :seed_branch
    })

    try do
      assert_raise ArgumentError, "maintenance operation is required", fn ->
        Delivest.ExampleSeed.seed_catalog()
      end
    after
      Process.delete({Delivest.MaintenanceTask, :context})
    end
  end
end
