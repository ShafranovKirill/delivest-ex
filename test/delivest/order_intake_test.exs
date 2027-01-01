defmodule Delivest.OrderIntakeTest do
  use ExUnit.Case, async: true

  alias Delivest.{Gateway, OrderIntake}
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.{BranchInfo, FulfillmentSettings, IntakeSettings}
  alias Delivest.Integrations.Crm.BranchSettings

  @now ~U[2027-01-01 21:00:00Z]

  defp decision(info, franchise \\ %{}, opts \\ []) do
    OrderIntake.decide(
      %{info: struct(BranchInfo, info)},
      franchise,
      Keyword.merge([now: @now, physical_open?: true], opts)
    )
  end

  test "separate reasons preserve maintenance, configuration and pause priority" do
    info = %{
      maintenance_enabled: true,
      fulfillment: %FulfillmentSettings{pickup: false},
      intake: %IntakeSettings{paused_until: ~U[2027-01-01 22:00:00Z]}
    }

    assert decision(info).methods.pickup.reason == :storefront_maintenance

    assert decision(%{info | maintenance_enabled: false}).methods.pickup.reason ==
             :fulfillment_unavailable

    assert decision(%{info | maintenance_enabled: false, fulfillment: %FulfillmentSettings{}}).methods.pickup.reason ==
             :branch_paused

    assert decision(
             %{info | maintenance_enabled: false, fulfillment: %FulfillmentSettings{}},
             %{},
             physical_open?: false
           ).methods.pickup.reason == :branch_paused
  end

  test "load expires exactly at boundary and closure is distinct" do
    info = %{intake: %IntakeSettings{load_until: @now, load_minutes: 20}}
    assert decision(info).intake.mode == :normal
    assert decision(info, %{}, physical_open?: false).methods.delivery.reason == :branch_closed
  end

  test "franchise maintenance precedes branch maintenance" do
    state = decision(%{maintenance_enabled: true}, %{maintenance_enabled: true})
    assert state.maintenance == %{enabled: true, reason: :franchise}
  end

  test "source-specific platform refusal does not block local fulfillment" do
    state = decision(%{}, %{}, source: %{provider: nil, reason: :platform_disabled})
    assert state.route_reason == :platform_disabled
    assert state.methods.delivery.available?

    disabled_source = decision(%{}, %{}, source: %{provider: nil, reason: nil})
    assert disabled_source.route_reason == nil

    state = OrderIntake.decide(%{info: %BranchInfo{}}, %{}, now: @now)
    assert state.methods.delivery.reason == :schedule_unknown
  end

  test "CRM provider follows source and platform route" do
    branch = %Branch{
      info: %BranchInfo{crm: %BranchSettings{enabled: true, provider: :iiko, sources: ["app"]}}
    }

    assert Gateway.source_provider(branch, :app, %{provider: :iiko}) ==
             %{provider: :iiko, reason: nil}

    assert Gateway.source_provider(branch, :pos, %{provider: :iiko}) ==
             %{provider: nil, reason: nil}

    assert Gateway.source_provider(branch, :app, %{provider: nil}) ==
             %{provider: nil, reason: :platform_disabled}
  end

  test "ordering window stops at cutoff after local midnight while physical service continues" do
    schedule =
      Map.new(~w(monday tuesday wednesday thursday friday saturday sunday), fn day ->
        {day,
         %{
           "enabled" => true,
           "open" => "20:00",
           "close" => "02:00",
           "order_until" => "00:30"
         }}
      end)

    info = %BranchInfo{timezone: "Europe/Moscow", working_hours: schedule}
    before_cutoff = ~U[2027-01-01 21:29:00Z]
    after_cutoff = ~U[2027-01-01 21:31:00Z]

    assert Delivest.Oms.physical_open?(info, after_cutoff)
    assert Delivest.Oms.ordering_open?(info, before_cutoff)
    refute Delivest.Oms.ordering_open?(info, after_cutoff)
  end
end
