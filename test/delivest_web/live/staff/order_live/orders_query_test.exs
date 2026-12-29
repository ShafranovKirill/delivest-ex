defmodule DelivestWeb.Staff.OrderLive.OrdersQueryTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias DelivestWeb.Staff.OrderLive.OrdersQuery

  test "valid chart drilldown is retained and invalid hour is ignored" do
    branch = insert(:branch)

    parsed =
      OrdersQuery.parse(%{"period" => "today", "hour" => "18", "sold" => "true"}, branch.id)

    assert parsed.selected.hour == 18
    assert parsed.filters.hour == 18
    assert parsed.filters.sold
    assert parsed.query["hour"] == "18"
    assert parsed.query["sold"] == "true"

    invalid = OrdersQuery.parse(%{"hour" => "24", "sold" => "false"}, branch.id)
    assert invalid.filters.hour == nil
    refute invalid.filters.sold
    refute Map.has_key?(invalid.query, "hour")
    refute Map.has_key?(invalid.query, "sold")
  end

  test "active period spans all dates and filters final states" do
    branch = insert(:branch)
    parsed = OrdersQuery.parse(%{"period" => "active", "cursor" => "opaque"}, branch.id)

    assert parsed.filters.active
    assert parsed.filters.date_from == nil
    assert parsed.filters.date_to == nil
    assert parsed.query["period"] == "active"
    assert parsed.page.cursor == "opaque"
    assert parsed.query["cursor"] == "opaque"
  end

  test "page sizes are canonical before fetching orders" do
    branch = insert(:branch)

    assert OrdersQuery.parse(%{}, branch.id).page.page_size == 20

    for legacy <- ["10", "25"] do
      parsed = OrdersQuery.parse(%{"page_size" => legacy, "page" => "2"}, branch.id)
      assert parsed.page == %{page: 2, page_size: 20, cursor: ""}
      assert parsed.query["page_size"] == 20
    end

    for size <- ["20", "50", "100"] do
      parsed = OrdersQuery.parse(%{"page_size" => size}, branch.id)
      assert parsed.page.page_size == String.to_integer(size)
      assert parsed.query["page_size"] == String.to_integer(size)
    end

    assert OrdersQuery.parse(%{"page_size" => "1"}, branch.id).page.page_size == 20
  end
end
