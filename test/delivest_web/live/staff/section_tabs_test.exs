defmodule DelivestWeb.Staff.SectionTabsTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest
  alias DelivestWeb.Staff.SectionTabs

  defp panel(key, errors \\ false),
    do: %{key: key, label: key, errors: errors, inner_block: fn _, _ -> key end}

  defp document(id, panels) do
    render_component(&SectionTabs.section_tabs/1, id: id, label: "Fixture", panel: panels)
    |> LazyHTML.from_fragment()
  end

  test "empty and single-panel forms have no tab menu" do
    empty = document("empty-sections", [])
    assert LazyHTML.query(empty, "#empty-sections .staff-section-empty") |> Enum.any?()
    refute LazyHTML.query(empty, "#empty-sections [role=tablist]") |> Enum.any?()

    single = document("one-section", [panel("first")])
    assert LazyHTML.query(single, "#one-section-panel-first:not([hidden])") |> Enum.any?()
    refute LazyHTML.query(single, "#one-section [role=tablist]") |> Enum.any?()
  end

  test "two instances retain separate stable IDs and error state" do
    first = document("tabs-a", [panel("first"), panel("second", true)])
    second = document("tabs-b", [panel("first"), panel("second")])

    assert LazyHTML.query(
             first,
             "#tabs-a-tab-second[aria-controls=tabs-a-panel-second][data-server-errors=true]"
           )
           |> Enum.any?()

    assert LazyHTML.query(first, "#tabs-a-panel-second[hidden][role=tabpanel]") |> Enum.any?()

    assert LazyHTML.query(
             first,
             "#tabs-a-tab-second .staff-section-error-badge[aria-label=Error]"
           )
           |> Enum.any?()

    assert LazyHTML.query(second, "#tabs-b-tab-first[aria-selected=true][tabindex='0']")
           |> Enum.any?()

    refute LazyHTML.query(second, "#tabs-a-tab-first") |> Enum.any?()
  end
end
