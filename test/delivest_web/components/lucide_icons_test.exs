defmodule DelivestWeb.LucideIconsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias DelivestWeb.{CoreComponents, LucideIcons}

  test "renders the exact pinned Lucide geometry without client assets" do
    html =
      render_component(&CoreComponents.icon/1, name: "panel-left", class: "size-5 text-primary")

    assert html =~ ~s(data-lucide="panel-left")
    assert html =~ ~s(viewBox="0 0 24 24")
    assert html =~ ~s(stroke-width="2")
    assert html =~ ~s(stroke-linecap="round")
    assert html =~ ~s(stroke-linejoin="round")
    assert html =~ ~s(aria-hidden="true")
    assert html =~ ~s(focusable="false")
    assert html =~ "size-5 text-primary"
    assert html =~ LucideIcons.body!("panel-left")
    refute html =~ "<span"
    refute html =~ "<script"
    refute html =~ "<use"
    refute html =~ "mask"
  end

  test "legacy inputs and Lucide names resolve to the same SVG" do
    for {legacy, canonical} <- [
          {"hero-x-mark", "x"},
          {"hero-building-storefront", "store"},
          {"hero-language", "languages"},
          {"hero-arrow-right-on-rectangle", "log-out"},
          {"hero-star-solid", "star"},
          {"hero-star-mini", "star"}
        ] do
      assert LucideIcons.resolve!(legacy) == canonical

      assert render_component(&CoreComponents.icon/1, name: legacy) ==
               render_component(&CoreComponents.icon/1, name: canonical)

      assert render_component(&CoreComponents.icon/1, name: "lucide-#{canonical}") ==
               render_component(&CoreComponents.icon/1, name: canonical)
    end
  end

  test "every icon input in the Phoenix source has real Lucide geometry" do
    files = Path.wildcard(Path.expand("../../../lib/**/*.{ex,heex}", __DIR__))
    assert files != []

    names =
      for file <- files,
          [name] <- Regex.scan(~r/hero-[a-z0-9-]+/, File.read!(file)),
          uniq: true,
          do: name

    assert length(names) > 100

    for name <- names do
      canonical = LucideIcons.resolve!(name)
      body = LucideIcons.body!(canonical)
      assert body != "", "#{name} has no SVG geometry"
      assert render_component(&CoreComponents.icon/1, name: name) =~ body
    end

    # Bare Lucide inputs can be added as well as the compatibility inputs above.
    for file <- files,
        [_, name] <- Regex.scan(~r/<\.icon\b[^>]*\bname="([a-z0-9-]+)"/s, File.read!(file)) do
      assert LucideIcons.body!(LucideIcons.resolve!(name)) != ""
    end
  end

  test "every generated icon renders and unknown names fail explicitly" do
    for name <- LucideIcons.names() do
      html = render_component(&CoreComponents.icon/1, name: name)
      assert html =~ ~s(data-lucide="#{name}")
      assert html =~ LucideIcons.body!(name)
    end

    assert_raise ArgumentError, fn -> LucideIcons.resolve!("missing-icon") end
    assert_raise KeyError, fn -> LucideIcons.resolve!("hero-missing-icon") end
  end
end
