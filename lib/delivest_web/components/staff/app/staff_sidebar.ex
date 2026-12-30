defmodule DelivestWeb.StaffSidebar do
  use DelivestWeb, :html

  import Delivest.Identity.Acl

  attr :current_page, :atom, default: nil
  attr :current_staff, :map, default: nil
  attr :current_branch, :map, default: nil
  attr :scope_branch, :map, default: nil
  attr :navigation_branch, :map, default: nil
  attr :staff_branches, :list, default: []
  attr :current_path, :string, default: nil
  attr :current_uri, :string, default: nil
  attr :new_orders_count, :integer, default: 0
  attr :page_navigation, :any, default: nil
  attr :capability_revision, :integer, default: 0
  attr :prepared_entries, :any, default: nil
  attr :prepared_settings, :any, default: nil

  def staff_sidebar(assigns) do
    network_analytics? = DelivestWeb.StaffNav.network_analytics_path?(assigns.current_path)
    network_report? = DelivestWeb.StaffNav.network_report_path?(assigns.current_path)

    navigation_branch =
      if network_analytics? or network_report?,
        do: nil,
        else: assigns.navigation_branch || assigns.current_branch

    navigation_branch =
      navigation_branch && Delivest.Identity.prepare_branch_form(navigation_branch)

    entries =
      assigns.prepared_entries ||
        DelivestWeb.StaffNav.entries(
          assigns.current_staff,
          navigation_branch,
          if(network_analytics? or network_report?, do: nil, else: assigns.current_branch)
        )

    entries =
      if assigns.scope_branch do
        entries
      else
        Enum.map(entries, fn
          %{id: :main, entries: items} = section ->
            %{
              section
              | entries:
                  Enum.map(items, fn
                    %{id: :dashboard} = item -> %{item | path: ~p"/staff/dashboard"}
                    item -> item
                  end)
            }

          section ->
            section
        end)
      end

    entries =
      if DelivestWeb.StaffNav.network_analytics_path?(assigns.current_path) do
        network_analytics =
          entries
          |> Enum.flat_map(& &1.entries)
          |> Enum.find(&(&1.id == :analytics))

        Enum.map(entries, fn section ->
          %{
            section
            | entries:
                Enum.map(section.entries, fn
                  %{id: :analytics} -> network_analytics
                  item -> item
                end)
                |> Enum.reject(&is_nil/1)
          }
        end)
      else
        entries
      end

    return_source = assigns.current_uri || assigns.current_path

    entries =
      Enum.map(entries, fn section ->
        %{
          section
          | entries:
              Enum.map(
                section.entries,
                &contextual_entry(&1, assigns.scope_branch, return_source)
              )
        }
      end)

    assigns = assign(assigns, entries: entries)

    ~H"""
    <aside
      data-capability-revision={@capability_revision}
      id="main-sidebar"
      data-slot="sidebar"
      data-sidebar="sidebar"
      aria-label={gettext("Menu")}
      class="staff-sidebar fixed z-50 flex flex-col transition-[width] duration-300"
    >
      <div data-slot="sidebar-header" data-sidebar="header" class="staff-sidebar-header">
        <div id="sidebar-top-row" class="staff-sidebar-top-row">
          <.link
            id="sidebar-home"
            href={~p"/staff"}
            data-sidebar="menu-button"
            class="staff-sidebar-brand"
            title={gettext("Branches")}
            aria-label={gettext("Branches")}
          >
            <span class="staff-sidebar-brand-icon">
              <img src={~p"/images/logo-dark.png"} alt="" class="size-5 object-contain dark:hidden" />
              <img
                src={~p"/images/logo-white.png"}
                alt=""
                class="hidden size-5 object-contain dark:block"
              />
            </span>
            <span class="staff-sidebar-label min-w-0 flex-1 truncate font-semibold tracking-tight">
              {gettext("Branches")}
            </span>
          </.link>
          <DelivestWeb.NewOrdersBell.new_orders_bell
            :if={@scope_branch && can?(@current_staff, "orders.read")}
            count={@new_orders_count}
            branch={@scope_branch}
          />
        </div>
      </div>

      <nav data-slot="sidebar-content" data-sidebar="content" class="staff-sidebar-content">
        <div
          :for={section <- Enum.filter(@entries, &(&1.id == :main))}
          id={"nav-section-#{section.id}"}
          data-slot="sidebar-group"
          data-sidebar="group"
        >
          <ul data-slot="sidebar-menu" data-sidebar="menu" class="staff-sidebar-menu">
            <li
              :for={entry <- section.entries}
              data-slot="sidebar-menu-item"
              data-sidebar="menu-item"
            >
              <%= if entry.kind == :group do %>
                <% active = group_active?(entry, @current_page, @current_path) %>
                <.sidebar_details
                  id={"sidebar-group-#{entry.id}"}
                  item={primary_item(entry)}
                  open={active}
                >
                  <DelivestWeb.Staff.LocalNavigation.local_navigation
                    id_prefix="sidebar-"
                    group_id={if active, do: nil, else: entry.id}
                    items_override={group_items(entry, @current_staff, @navigation_branch)}
                    staff={@current_staff}
                    branch={@current_branch}
                    navigation_branch={@navigation_branch}
                    current_page={@current_page}
                    current_path={@current_path}
                    scope_branch={@scope_branch}
                    return_source={@current_uri || @current_path}
                  />
                  {if active, do: @page_navigation}
                </.sidebar_details>
              <% else %>
                <%= if @page_navigation && @current_page in entry.pages do %>
                  <.sidebar_details id={"sidebar-group-#{entry.id}"} item={entry} open>
                    {@page_navigation}
                  </.sidebar_details>
                <% else %>
                  <.nav_link item={entry} current_page={@current_page} />
                <% end %>
              <% end %>
            </li>
          </ul>

          <ul
            :for={section <- Enum.filter(@entries, &(&1.id == :settings))}
            id="nav-section-settings"
            data-slot="sidebar-menu"
            data-sidebar="menu"
            class="staff-sidebar-menu staff-sidebar-settings"
          >
            <li :for={entry <- section.entries} data-slot="sidebar-menu-item" data-sidebar="menu-item">
              <% active = not is_nil(DelivestWeb.StaffNav.active_setting(@current_path)) %>
              <.sidebar_details id="sidebar-group-settings" item={entry} open={active}>
                <DelivestWeb.Staff.SettingsComponents.settings_navigation
                  variant={:sidebar}
                  id_prefix="sidebar-"
                  staff={@current_staff}
                  branches={@staff_branches}
                  selected={@navigation_branch && @navigation_branch.id}
                  current_path={@current_path}
                  scope_branch={@scope_branch}
                  return_source={@current_uri || @current_path}
                  prepared_settings={@prepared_settings}
                />
                {if active, do: @page_navigation}
              </.sidebar_details>
            </li>
          </ul>
        </div>
      </nav>

      <div data-slot="sidebar-footer" data-sidebar="footer" class="staff-sidebar-footer">
        <DelivestWeb.StaffProfileMenu.staff_profile_menu current_staff={@current_staff} />
      </div>
    </aside>

    <div
      id="staff-sidebar-overlay"
      class="staff-sidebar-overlay fixed inset-0 z-40 bg-black/30"
      phx-click={JS.dispatch("sidebar:toggle-open")}
      aria-hidden="true"
    >
    </div>
    """
  end

  defp contextual_entry(%{kind: :group, items: items} = group, scope_branch, return_source) do
    %{group | items: Enum.map(items, &contextual_entry(&1, scope_branch, return_source))}
  end

  defp contextual_entry(%{path: path} = item, scope_branch, return_source) do
    %{
      item
      | path:
          DelivestWeb.StaffBranchPath.contextual_navigation_path(
            path,
            scope_branch,
            return_source
          )
    }
  end

  defp primary_item(group) do
    first = hd(group.items)
    %{first | label: group.label, icon: group.icon, pages: Enum.flat_map(group.items, & &1.pages)}
  end

  defp group_items(%{id: :menu}, staff, branch),
    do: DelivestWeb.StaffNav.menu_items(staff, branch)

  defp group_items(group, _staff, _branch), do: group.items

  defp group_active?(%{id: :menu}, page, path),
    do:
      page == :categories or
        not is_nil(DelivestWeb.Staff.ProductLive.ProductTags.section(path)) or
        (is_binary(path) and String.contains?(path, "/products/operations"))

  defp group_active?(%{id: :marketing}, :marketing, _path), do: true

  defp group_active?(%{id: :network_reports}, _page, path),
    do: DelivestWeb.StaffNav.network_report_path?(path)

  defp group_active?(group, page, _path),
    do: Enum.any?(group.items, &(page in &1.pages))

  attr :id, :string, required: true
  attr :item, :map, required: true
  attr :open, :boolean, default: false
  slot :inner_block, required: true

  defp sidebar_details(assigns) do
    ~H"""
    <details
      id={@id}
      open={@open}
      data-current-group={to_string(@open)}
      phx-hook=".SidebarGroup"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary
        id={"#{@id}-toggle"}
        data-slot="sidebar-menu-button"
        data-sidebar="menu-button"
        data-active={to_string(@open)}
        title={@item.label}
        aria-label={@item.label}
        class="staff-sidebar-button"
      >
        <.icon name={@item.icon} class="staff-sidebar-menu-icon" />
        <span>{@item.label}</span>
        <.icon name="chevron-right" class="staff-sidebar-disclosure" />
      </summary>
      {render_slot(@inner_block)}
    </details>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SidebarGroup">
      export default {
        mounted() {
          this.current = this.el.dataset.currentGroup === "true"
        },
        updated() {
          const current = this.el.dataset.currentGroup === "true"
          if (current && !this.current) this.el.open = true
          this.current = current
        }
      }
    </script>
    """
  end

  attr :item, :map, required: true
  attr :current_page, :atom, default: nil

  defp nav_link(assigns) do
    ~H"""
    <.link
      navigate={@item.path}
      title={@item.label}
      aria-label={@item.label}
      data-slot="sidebar-menu-button"
      data-sidebar="menu-button"
      data-active={to_string(@current_page in @item.pages)}
      aria-current={@current_page in @item.pages && "page"}
      class="staff-sidebar-button"
    >
      <.icon name={@item.icon} class="staff-sidebar-menu-icon" />
      <span>{@item.label}</span>
    </.link>
    """
  end
end
