defmodule Delivest.OrderIntakeReadTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory

  alias Delivest.{Gateway, OrderIntake}
  alias Delivest.Identity.Branch.{BranchInfo, FulfillmentSettings}
  alias Delivest.Integrations.Crm.BranchSettings

  test "public read applies saved branch settings and current ordering cutoff" do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      timezone: "Europe/Moscow",
      fulfillment: %FulfillmentSettings{pickup: false},
      working_hours: %{
        "friday" => %{
          "enabled" => true,
          "open" => "20:00",
          "close" => "02:00",
          "order_until" => "00:30"
        }
      }
    })

    assert {:ok, before_cutoff} = OrderIntake.read(branch.id, ~U[2027-01-01 21:29:00Z])
    assert before_cutoff.methods.delivery.available?
    assert before_cutoff.methods.pickup.reason == :fulfillment_unavailable

    assert {:ok, after_cutoff} = OrderIntake.read(branch.id, ~U[2027-01-01 21:31:00Z])
    assert after_cutoff.physical_open?
    refute after_cutoff.ordering_open?
    assert after_cutoff.methods.delivery.reason == :branch_closed
  end

  test "gateway route retains source and platform decisions" do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{enabled: true, provider: :iiko, sources: ["app", "pos"]}
    })

    loaded = Repo.preload(branch, :info, force: true)
    enabled = Gateway.mode(loaded, %{iiko: true})
    disabled = Gateway.mode(loaded, %{iiko: false})

    assert Gateway.source_provider(loaded, :app, enabled).provider == :iiko
    assert Gateway.source_provider(loaded, :pos, enabled).provider == :iiko
    assert Gateway.source_provider(loaded, :staff, enabled) == %{provider: nil, reason: nil}

    assert Gateway.source_provider(loaded, :app, disabled) ==
             %{provider: nil, reason: :platform_disabled}

    assert {:ok, snapshot} = OrderIntake.read(branch.id, ~U[2027-01-01 21:00:00Z], :staff)
    assert snapshot.source_provider == nil
    assert snapshot.route_reason == nil
  end
end
