defmodule DelivestWeb.Staff.SubsectionNavigation do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :entries, :list, required: true
  attr :sidebar, :boolean, default: false
  attr :content, :boolean, default: false

  def subsection_navigation(assigns) do
    assigns =
      assign(assigns, grouped_entries: Enum.chunk_by(assigns.entries, &Map.get(&1, :group)))

    ~H"""
    <ul
      :if={@sidebar && @entries != []}
      id={@id}
      phx-hook="ActiveSectionNav"
      aria-label={@label}
      data-slot="sidebar-menu-sub"
      data-sidebar="menu-sub"
      class="staff-sidebar-submenu"
    >
      <%= for group <- @grouped_entries do %>
        <li
          :if={hd(group)[:group]}
          class="px-3 pt-3 pb-1 text-xs font-semibold uppercase tracking-wide text-base-content/70"
        >
          {hd(group)[:group]}
        </li>
        <li :for={entry <- group} data-slot="sidebar-menu-sub-item" data-sidebar="menu-sub-item">
          <.link
            id={entry.id}
            navigate={entry.path}
            title={entry.label}
            data-slot="sidebar-menu-sub-button"
            data-sidebar="menu-sub-button"
            data-active={to_string(entry.active)}
            class={["staff-sidebar-sub-button", entry.active && "staff-menu-active"]}
            aria-current={entry.active && "page"}
          >
            <span>{entry.label}</span>
          </.link>
        </li>
      <% end %>
    </ul>
    <nav
      :if={!@sidebar && @entries != []}
      id={@id}
      phx-hook="ActiveSectionNav"
      aria-label={@label}
      class={[
        @content && "staff-content-nav",
        "staff-subsection-tabs staff-tabs staff-tabs-box rounded-none max-w-full flex-nowrap overflow-x-auto whitespace-nowrap"
      ]}
    >
      <%= for group <- @grouped_entries do %>
        <span
          :if={hd(group)[:group]}
          class="self-center px-2 text-xs font-semibold text-base-content/70"
        >{hd(group)[:group]}</span>
        <.link
          :for={entry <- group}
          id={entry.id}
          navigate={if(String.starts_with?(entry.path, "#"), do: nil, else: entry.path)}
          href={if(String.starts_with?(entry.path, "#"), do: entry.path)}
          class={["staff-tab shrink-0", entry.active && "staff-tab-active"]}
          aria-current={entry.active && "page"}
        >
          {entry.label}
        </.link>
      <% end %>
    </nav>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :entries, :list, required: true
  slot :inner_block, required: true

  def content_layout(assigns) do
    ~H"""
    <div class="staff-content-navigation">
      <div class={["staff-content-layout", @entries == [] && "staff-content-layout-no-nav"]}>
        <.subsection_navigation id={@id} label={@label} entries={@entries} content />
        <div class="staff-content-surface">{render_slot(@inner_block)}</div>
      </div>
    </div>
    """
  end

  attr :active, :atom, required: true

  slot :tab, required: true do
    attr :value, :atom, required: true
    attr :icon, :string
  end

  def integration_tabs(assigns) do
    ~H"""
    <div
      id="integration-header-tabs"
      phx-hook="ActiveSectionNav"
      data-slot="tabs-list"
      role="group"
      aria-label={gettext("Page sections")}
      class="staff-header-route-tabs staff-header-inner-tabs inline-flex w-fit max-w-full gap-1 overflow-x-auto whitespace-nowrap"
    >
      <button
        :for={tab <- @tab}
        type="button"
        phx-click="tab"
        phx-value-tab={tab.value}
        data-slot="tabs-trigger"
        data-state={if @active == tab.value, do: "active", else: "inactive"}
        aria-pressed={to_string(@active == tab.value)}
        class={[
          "staff-header-route-tab inline-flex shrink-0 items-center gap-2 focus-visible:outline-2 focus-visible:outline-primary",
          @active == tab.value && "staff-tab-active"
        ]}
      >
        <.icon name={tab[:icon] || integration_icon(tab.value)} class="size-4" />
        {render_slot(tab)}
      </button>
    </div>
    """
  end

  defp integration_icon(:settings), do: "hero-cog-6-tooth"
  defp integration_icon(:menu), do: "hero-book-open"
  defp integration_icon(:journal), do: "hero-queue-list"
  defp integration_icon(_), do: "hero-adjustments-horizontal"
end
