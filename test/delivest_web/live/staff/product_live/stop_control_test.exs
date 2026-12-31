defmodule DelivestWeb.Staff.ProductLive.StopControlTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias DelivestWeb.Staff.ProductLive.StopControl

  test "compact status is read only without stop permission" do
    html =
      render_component(&StopControl.stop_control/1,
        product: %{id: "product-1", name: "Soup"},
        stops: [],
        can_edit: false,
        compact: true
      )

    assert html =~ "Available"
    refute html =~ "product-stop-trigger"
    refute html =~ "product-stop-periods-product-1"
  end

  test "stop period trigger and choices retain native popover targets" do
    html =
      render_component(&StopControl.stop_control/1,
        product: %{id: "product-1", name: "Soup"},
        stops: [],
        can_edit: true,
        compact: true
      )

    assert html =~ "Available"
    html = LazyHTML.from_fragment(html)

    assert LazyHTML.query(
             html,
             "button[popovertarget='product-stop-periods-product-1'][type='button']"
           )
           |> Enum.count() == 3

    assert LazyHTML.query(
             html,
             "button[popovertarget='product-stop-periods-product-1'][popovertargetaction='hide']"
           )
           |> Enum.count() == 2

    assert LazyHTML.query(html, "button.product-stop-trigger[data-stopped='false']")
           |> Enum.count() == 1
  end
end
