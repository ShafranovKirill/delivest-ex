defmodule DelivestWeb.StaffHeader do
  use DelivestWeb, :html

  attr :current_staff, :map, default: nil
  attr :current_branch, :map, default: nil
  attr :network_working_branch, :map, default: nil
  attr :staff_branches, :list, default: []
  attr :franchise_name, :string, default: nil
  attr :current_path, :string, default: nil
  attr :current_uri, :string, default: nil
  attr :settings_branch, :any, default: nil
  attr :page_title, :string, default: nil
  attr :group_title, :string, default: nil
  attr :workspace, :boolean, default: false
  attr :page_header, :any, default: nil
  attr :route_entries, :list, default: []
  attr :upper_picker, :boolean, default: false
  attr :settings_route, :boolean, default: false
  attr :kitchen_status, :any, default: nil
  attr :kitchen_late_orders, :list, default: []
  slot :compact_actions

  slot :back_link do
    attr :to, :string, required: true
    attr :label, :string, required: true
  end

  slot :title_content
  slot :action
  slot :navigation

  def staff_header(assigns) do
    branch = scope_branch(assigns.current_path, assigns.current_branch, assigns.settings_branch)

    switcher_branch =
      if client_path?(assigns.current_path), do: assigns.current_branch, else: branch

    assigns = assign(assigns, scope_branch: branch, switcher_branch: switcher_branch)

    assigns =
      assign(assigns,
        active_route_label:
          Enum.find_value(assigns.route_entries, fn entry -> entry.active && entry.label end)
      )

    ~H"""
    <header
      id="staff-header"
      phx-hook=".StaffHeaderHeight"
      class="staff-header fixed inset-x-0 top-0 z-30 flex items-center gap-2 px-3 lg:pl-6"
    >
      <div
        id="staff-header-sidebar-controls"
        class="staff-header-sidebar-controls flex shrink-0 items-center gap-1"
      >
        <.button
          variant="icon"
          id="header-sidebar-toggle"
          type="button"
          data-sidebar-toggle
          data-slot="sidebar-trigger"
          data-sidebar="trigger"
          phx-click={JS.dispatch("sidebar:toggle")}
          data-expand-label={gettext("Expand menu")}
          data-collapse-label={gettext("Collapse menu")}
          aria-controls="main-sidebar"
          aria-expanded="false"
          aria-label={gettext("Expand menu")}
          title={gettext("Expand menu")}
          class="shrink-0"
        >
          <.icon name="panel-left" class="size-5" />
        </.button>
        {render_slot(@compact_actions)}
      </div>
      <span
        id="staff-header-separator"
        aria-hidden="true"
        class="h-6 w-px shrink-0 bg-base-300"
      />
      <div id="staff-header-branch" class="staff-header-branch flex min-w-0 items-center">
        <div
          :if={DelivestWeb.StaffNav.network_report_path?(@current_path)}
          id="header-network-scope"
          class="staff-branch-static"
        >
          <img src={~p"/images/admin/logo-gray.svg"} alt="" class="staff-branch-mark" />
          <DelivestWeb.BranchSwitcher.branch_label
            franchise_name={@franchise_name}
            branch_name={gettext("Entire network")}
          />
        </div>
        <DelivestWeb.BranchSwitcher.branch_switcher
          :if={!DelivestWeb.StaffNav.network_report_path?(@current_path)}
          current_branch={@switcher_branch}
          branches={@staff_branches}
          franchise_name={@franchise_name}
          section={DelivestWeb.StaffBranchPath.section(@current_path)}
          from={@current_uri || @current_path}
          aggregate={
            @current_path in ~w(/staff/dashboard /staff/statistics /staff/analytics/channels /staff/analytics/sources /staff/analytics/funnel /staff/analytics/customers /staff/analytics/comparison /staff/analytics/advertising)
          }
          aggregate_label={if(@current_path == "/staff/dashboard", do: gettext("All branches"))}
        />
        <.button
          :if={DelivestWeb.StaffNav.network_report_path?(@current_path) && @network_working_branch}
          variant="outline"
          id="header-network-return"
          navigate={DelivestWeb.StaffBranchPath.home(@network_working_branch)}
          class="truncate"
          title={gettext("Branch overview")}
        >
          <span class="truncate">{@network_working_branch.name}</span>
        </.button>
      </div>
      <div class="staff-header-title-wrap min-w-0">
        <h1
          id="staff-header-page-title"
          title={@page_title}
          class="min-w-0 font-semibold text-base-content"
        >
          <%= if @title_content == [] do %>
            <span class={@group_title && "staff-title-page"}>{@page_title || gettext("Dashboard")}</span>
            <span :if={@group_title} class="staff-title-group">{@group_title}</span>
          <% else %>
            {render_slot(@title_content)}
          <% end %>
        </h1>
        <details
          :if={@upper_picker && length(@route_entries) > 1 && @title_content == []}
          id="staff-title-picker"
          phx-hook=".StaffTitlePicker"
          class="staff-header-title-picker"
        >
          <summary
            aria-label={@active_route_label || @page_title}
            title={@active_route_label || @page_title}
          >
            {@active_route_label || @page_title || gettext("Dashboard")}
            <.icon name="hero-chevron-down" class="size-4" />
          </summary>
          <nav
            id={if(@settings_route, do: "settings-navigation", else: "staff-section-navigation")}
            aria-label={gettext("Page sections")}
            class="staff-header-title-menu"
          >
            <.link
              :for={entry <- @route_entries}
              id={entry.id}
              navigate={entry.path}
              aria-current={entry.active && "page"}
              class="staff-header-title-option"
            >
              <.icon :if={entry[:icon]} name={entry.icon} class="size-4" />{entry.label}
            </.link>
          </nav>
        </details>
      </div>
      <div :if={@back_link != [] || @action != []} id="staff-header-page-actions">
        <.back_link :for={back <- @back_link} to={back.to} label={back.label} />
        {render_slot(@action)}
      </div>
      <div class="ml-auto flex shrink-0 items-center gap-2">
        <DelivestWeb.KitchenControl.kitchen_late_alert
          :if={orders_route?(@current_path)}
          orders={@kitchen_late_orders}
          branch={@current_branch}
          variant={:header}
        />
        <DelivestWeb.KitchenControl.kitchen_indicator
          :if={working_context?(@current_path)}
          status={@kitchen_status}
        />
      </div>
      <div :if={@navigation != []} id="staff-header-navigation">{render_slot(@navigation)}</div>
    </header>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".StaffHeaderHeight">
      export default {
        mounted() {
          this.shell = this.el.closest(".foundation-shell")
          this.measure = () => this.shell?.style.setProperty("--staff-header-height", `${this.el.offsetHeight}px`)
          this.resize = new ResizeObserver(this.measure)
          this.resize.observe(this.el)
          this.measure()
        },
        updated() { this.measure?.() },
        destroyed() { this.resize?.disconnect() }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".StaffTitlePicker">
      export default {
        mounted() {
          this.onToggle = () => {
            if (this.el.open) this.el.querySelector('[aria-current="page"]')?.focus()
          }
          this.onOutside = event => {
            if (this.el.open && !this.el.contains(event.target)) this.el.open = false
          }
          this.onKeydown = event => {
            if (event.key === "Escape" && this.el.open) {
              event.preventDefault()
              this.el.open = false
              this.el.querySelector("summary")?.focus()
            }
          }
          this.el.addEventListener("toggle", this.onToggle)
          this.el.addEventListener("keydown", this.onKeydown)
          document.addEventListener("pointerdown", this.onOutside)
        },
        destroyed() {
          this.el.removeEventListener("toggle", this.onToggle)
          this.el.removeEventListener("keydown", this.onKeydown)
          document.removeEventListener("pointerdown", this.onOutside)
        }
      }
    </script>
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true

  def back_link(assigns) do
    ~H"""
    <.link navigate={@to} class="staff-header-back" aria-label={@label} title={@label}>
      <.icon name="hero-arrow-left" class="size-5" />
      <span class="staff-header-back-long">{@label}</span>
      <span class="staff-header-back-short">{gettext("Back")}</span>
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :entries, :list, required: true
  attr :inner, :boolean, default: false

  def route_tabs(assigns) do
    ~H"""
    <nav
      :if={@entries != [] && (@inner || length(@entries) > 1)}
      id={@id}
      phx-hook="ActiveSectionNav"
      aria-label={@label}
      class={["staff-header-route-tabs", @inner && "staff-header-inner-tabs"]}
    >
      <.link
        :for={entry <- @entries}
        id={entry.id}
        navigate={entry.path}
        aria-current={entry.active && "page"}
        class={["staff-header-route-tab", entry.active && "staff-tab-active"]}
      >
        <.icon :if={entry[:icon]} name={entry.icon} class="size-4" />
        {entry.label}
      </.link>
    </nav>
    """
  end

  def back_item(assigns, branch, scope_branch, prepared \\ nil)

  def back_item(%{socket: %{view: view}} = assigns, branch, scope_branch, prepared) do
    custom =
      if function_exported?(view, :staff_back_item, 1), do: view.staff_back_item(assigns)

    if is_nil(custom) do
      DelivestWeb.StaffNav.back_target(
        assigns.current_staff,
        branch,
        assigns[:current_path],
        scope_branch,
        assigns[:current_uri],
        prepared
      )
    else
      custom
    end
  end

  def back_item(_assigns, _branch, _scope_branch, _prepared), do: nil

  def explicit_back?(%{socket: %{view: view}}),
    do: function_exported?(view, :staff_back_item, 1)

  def explicit_back?(_assigns), do: false

  def page_header(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_page_header, 1), do: view.staff_page_header(assigns)
  end

  def page_navigation(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_page_navigation, 1),
      do: view.staff_page_navigation(assigns)
  end

  def header_action(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_header_action, 1), do: view.staff_header_action(assigns)
  end

  def compact_actions(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_header_compact_actions, 1),
      do: view.staff_header_compact_actions(assigns)
  end

  def title_content(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_header_title_content, 1),
      do: view.staff_header_title_content(assigns)
  end

  def settings_branch(assigns) do
    branches = assigns[:staff_branches] || []

    Enum.find_value(
      [assigns[:settings_scope_branch], assigns[:selected_branch], assigns[:branch]],
      fn candidate ->
        if candidate && Map.get(candidate, :id) && Map.get(candidate, :slug) &&
             Enum.any?(branches, &(&1.id == candidate.id)),
           do: candidate
      end
    )
  end

  def navigation_branch_from_assigns(assigns) do
    branches = assigns[:staff_branches] || []

    accessible = fn candidate ->
      if candidate && Map.get(candidate, :id) && Map.get(candidate, :slug) &&
           Enum.any?(branches, &(&1.id == candidate.id)),
         do: candidate
    end

    scope_branch_from_assigns(assigns) ||
      Enum.find_value(
        [assigns[:navigation_branch], settings_branch(assigns), assigns[:current_branch]],
        accessible
      ) || List.first(branches)
  end

  @own_title_actions [:new, :edit, :show, :details, :full, :first_order, :sale, :codes]

  def group_title(_entries, _settings_entries, _path, action)
      when action in @own_title_actions, do: nil

  def group_title(entries, settings_entries, path, _action) do
    setting = exact_setting_entry(settings_entries, path)

    if setting && length(settings_entries) > 1 do
      gettext("Settings")
    else
      local_group_title(entries, path)
    end
  end

  defp local_group_title(entries, path) do
    case exact_local_entry(entries, path) do
      %{title_group: group} when not is_nil(group) ->
        if Enum.count(entries, &(&1.title_group == group)) > 1, do: group

      _ ->
        nil
    end
  end

  def network_working_branch(staff, path, branches) do
    if DelivestWeb.StaffNav.network_report_path?(path) do
      Enum.find(branches, &(&1.id == staff.last_selected_branch_id)) ||
        case branches do
          [branch] -> branch
          _ -> nil
        end
    end
  end

  def header_page_title(_entries, _settings_entries, _path, page_title, action)
      when action in @own_title_actions,
      do: page_title

  def header_page_title(entries, settings_entries, path, page_title, _action) do
    case exact_setting_entry(settings_entries, path) || exact_local_entry(entries, path) do
      %{label: label} -> label
      _ -> page_title
    end
  end

  defp exact_setting_entry(entries, path) do
    Enum.find(entries, fn entry -> entry.active && URI.parse(entry.path).path == path end)
  end

  defp exact_local_entry(entries, path) do
    Enum.find(entries, fn entry -> entry.active && URI.parse(entry.path).path == path end)
  end

  def scope_branch_from_assigns(assigns) do
    scope_branch(assigns[:current_path], assigns[:current_branch], settings_branch(assigns))
  end

  defp client_path?("/staff/clients"), do: true
  defp client_path?("/staff/clients/" <> _rest), do: true
  defp client_path?(_), do: false

  def scope_branch(path, current_branch, settings_branch) do
    cond do
      shared_integration?(path) ->
        nil

      String.starts_with?(path || "", "/staff/b/") ->
        current_branch

      String.starts_with?(path || "", "/staff/branches/") ->
        settings_branch

      path in [
        "/staff/settings",
        "/staff/settings/system",
        "/staff/settings/features",
        "/staff/settings/data-transfer",
        "/staff/settings/data-system",
        "/staff/integrations"
      ] ->
        settings_branch

      true ->
        nil
    end
  end

  def shared_integration?(path) when is_binary(path),
    do:
      String.match?(path, ~r{^/staff(?:/b/[^/]+)?/integrations/(?:dadata|zvonok|yookassa)$}) or
        path == "/staff/integrations/yandex-eda"

  def shared_integration?(_), do: false

  defp working_context?(path) when is_binary(path),
    do: String.match?(path, ~r{^/staff/b/[^/]+/(?:orders(?:/|$)|kitchen$|pos$)})

  defp working_context?(_), do: false

  def orders_route?(path) when is_binary(path),
    do: String.match?(path, ~r"^/staff(?:/b/[^/]+)?/orders(?:/[0-9a-f-]{36})?$")

  def orders_route?(_), do: false
end
