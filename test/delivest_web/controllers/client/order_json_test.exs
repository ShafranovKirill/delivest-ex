defmodule DelivestWeb.Client.OrderJSONTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Oms.Order.CrmSync
  alias DelivestWeb.Client.Order.OrderJSON

  test "only cancelled orders with a rejected certificate expose its public code" do
    branch = insert(:branch)
    order = Delivest.OrderFixtures.order_fixture(branch.id) |> Repo.preload(:items)
    invalid = %CrmSync{provider: "frontpad", last_error: "promo_certificate_invalid"}
    internal = %{invalid | last_error: "private diagnostic"}

    for render <- [&OrderJSON.create(%{order: &1}).data, &OrderJSON.active_order_data/1] do
      cancelled = render.(%{order | status: :cancelled, crm: invalid})
      assert cancelled.cancellation_error_code == "promo_certificate_invalid"
      refute Map.has_key?(cancelled, :crm)

      for {status, crm} <- [{:created, invalid}, {:cancelled, nil}, {:cancelled, internal}] do
        refute Map.has_key?(
                 render.(%{order | status: status, crm: crm}),
                 :cancellation_error_code
               )
      end
    end
  end
end
