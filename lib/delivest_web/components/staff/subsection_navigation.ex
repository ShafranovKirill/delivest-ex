defmodule DelivestWeb.Staff.SubsectionNavigation do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :entries, :list, required: true
  attr :sidebar, :boolean, default: false
  attr :content, :boolean, default: false

  def subsection_navigation(assigns) do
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
      <li :for={entry <- @entries} data-slot="sidebar-menu-sub-item" data-sidebar="menu-sub-item">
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
      <.link
        :for={entry <- @entries}
        id={entry.id}
        navigate={if(String.starts_with?(entry.path, "#"), do: nil, else: entry.path)}
        href={if(String.starts_with?(entry.path, "#"), do: entry.path)}
        class={["staff-tab shrink-0", entry.active && "staff-tab-active"]}
        aria-current={entry.active && "page"}
      >
        {entry.label}
      </.link>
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
      data-slot="tabs-list"
      role="group"
      aria-label={gettext("Page sections")}
      class="inline-flex w-fit max-w-full gap-1 overflow-x-auto rounded-box bg-base-200 p-1"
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
          "inline-flex h-8 shrink-0 items-center gap-2 whitespace-nowrap rounded-md px-3 text-sm font-medium focus-visible:outline-2 focus-visible:outline-primary",
          if(@active == tab.value,
            do: "bg-base-100 text-base-content shadow-sm",
            else: "text-base-content/65 hover:text-base-content"
          )
        ]}
      >
        <.icon :if={tab[:icon]} name={tab.icon} class="size-4" />
        {render_slot(tab)}
      </button>
    </div>
    """
  end
end
