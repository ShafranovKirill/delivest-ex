defmodule DelivestWeb.Staff.PaginationPolicyTest do
  use ExUnit.Case, async: true

  alias DelivestWeb.Staff.PaginationPolicy

  test "legacy and malformed sizes normalize before fetching rows" do
    assert PaginationPolicy.size("10") == 20
    assert PaginationPolicy.size("25") == 20
    assert PaginationPolicy.size("50") == 50
    assert PaginationPolicy.size("999") == 20
  end

  test "page clamps against filtered total" do
    assert PaginationPolicy.page("8", 21, 20) == 2
    assert PaginationPolicy.page("8", 0, 20) == 1
    assert PaginationPolicy.page("8", nil, 20) == 8
  end

  test "short lists hide only when all rows are fetched" do
    for total <- [0, 1, 10, 11, 19, 20] do
      refute PaginationPolicy.show?(total, 20, 1)
    end

    for total <- [21, 101] do
      assert PaginationPolicy.show?(total, 20, 1)
    end

    assert PaginationPolicy.show?(15, 10, 1)
    assert PaginationPolicy.show?(15, 20, 2)
    assert PaginationPolicy.show?(nil, 20, 1)
    assert PaginationPolicy.show?(15, 20, 1, true)
    assert PaginationPolicy.show?(30, 50, 1)
  end
end
