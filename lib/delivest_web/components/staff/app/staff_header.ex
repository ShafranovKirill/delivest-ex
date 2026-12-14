defmodule DelivestWeb.StaffHeader do
  use DelivestWeb, :html

  attr :current_staff, :map, default: nil
  attr :current_branch, :map, default: nil
  attr :staff_branches, :list, default: []
  attr :current_path, :string, default: nil
  attr :current_uri, :string, default: nil
  attr :settings_branch, :any, default: nil
  attr :page_title, :string, default: nil
  attr :workspace, :boolean, default: false
  attr :page_header, :any, default: nil
  attr :kitchen_status, :any, default: nil
  attr :kitchen_late_orders, :list, default: []
  slot :actions

  def staff_header(assigns) do
    branch = scope_branch(assigns.current_path, assigns.current_branch, assigns.settings_branch)

    assigns = assign(assigns, scope_branch: branch)

    ~H"""
    <header
      id="staff-header"
      class="staff-header fixed inset-x-0 top-0 z-30 flex items-center gap-2 px-3 lg:pl-6"
    >
      <div
        id="staff-header-sidebar-controls"
        class="staff-header-sidebar-controls flex shrink-0 items-center gap-1"
      >
        <button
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
          class="staff-button staff-icon-button shrink-0"
        >
          <.icon name="panel-left" class="size-5" />
        </button>
      </div>
      <span
        id="staff-header-separator"
        aria-hidden="true"
        class="h-6 w-px shrink-0 bg-base-300"
      />
      <div class={[
        "flex w-fit max-w-[40vw] min-w-0 items-center",
        @page_title && "min-w-[7.5rem] shrink-0 max-sm:w-[7.5rem]"
      ]}>
        <DelivestWeb.BranchSwitcher.branch_switcher
          current_branch={@scope_branch}
          branches={@staff_branches}
          section={DelivestWeb.StaffBranchPath.section(@current_path)}
          from={@current_uri || @current_path}
          network_allowed={
            not (DelivestWeb.StaffNav.network_analytics_path?(@current_path) or
                   String.contains?(@current_path || "", "/statistics") or
                   String.contains?(@current_path || "", "/analytics/")) or
              Delivest.Identity.can?(@current_staff, "statistics.network")
          }
          aggregate={
            @current_path in ~w(/staff/dashboard /staff/statistics /staff/analytics/channels /staff/analytics/sources /staff/analytics/funnel /staff/analytics/customers /staff/analytics/comparison /staff/analytics/advertising)
          }
          aggregate_label={if(@current_path == "/staff/dashboard", do: gettext("All branches"))}
        />
      </div>
      <h1
        :if={@page_title}
        id="staff-header-page-title"
        title={@page_title}
        class="min-w-0 font-semibold text-base-content max-sm:line-clamp-2 max-sm:wrap-anywhere max-sm:text-[0.8125rem]/[0.9375rem] sm:truncate sm:text-base"
      >
        {@page_title}
      </h1>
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
        <DelivestWeb.CommandPalette.command_palette_trigger />
      </div>
    </header>
    """
  end

  attr :ancestors, :list, default: []
  attr :current, :string, default: nil

  def breadcrumbs(assigns) do
    ~H"""
    <nav
      :if={@ancestors != [] && @current}
      data-slot="breadcrumb"
      aria-label={gettext("Breadcrumb")}
      class="mb-3 text-sm text-base-content/65"
    >
      <ol data-slot="breadcrumb-list" class="flex min-w-0 flex-wrap items-center gap-1.5 sm:gap-2">
        <%= for item <- @ancestors do %>
          <li data-slot="breadcrumb-item" class="inline-flex min-w-0 items-center">
            <.link
              id={item[:id]}
              patch={item[:patch] && item.path}
              navigate={!item[:patch] && item.path}
              data-slot="breadcrumb-link"
              class="wrap-anywhere transition-colors hover:text-base-content hover:underline"
            >{item.label}</.link>
          </li>
          <li data-slot="breadcrumb-separator" role="presentation" aria-hidden="true">
            <.icon name="hero-chevron-right" class="size-3.5" />
          </li>
        <% end %>
        <li data-slot="breadcrumb-item">
          <span data-slot="breadcrumb-page" aria-current="page" class="font-medium text-base-content">{@current}</span>
        </li>
      </ol>
    </nav>
    """
  end

  def breadcrumbs_for(assigns, branch, scope_branch, prepared \\ nil)

  def breadcrumbs_for(%{socket: %{view: view}} = assigns, branch, scope_branch, prepared) do
    custom =
      if function_exported?(view, :staff_breadcrumbs, 1), do: view.staff_breadcrumbs(assigns)

    custom ||
      DelivestWeb.StaffNav.breadcrumb_ancestors(
        assigns.current_staff,
        branch,
        assigns[:current_path],
        scope_branch,
        assigns[:current_uri],
        prepared
      )
  end

  def breadcrumbs_for(_assigns, _branch, _scope_branch, _prepared), do: []

  def page_header(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_page_header, 1), do: view.staff_page_header(assigns)
  end

  def page_navigation(%{socket: %{view: view}} = assigns) do
    if function_exported?(view, :staff_page_navigation, 1),
      do: view.staff_page_navigation(Map.put_new(assigns, :navigation_id_prefix, ""))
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

  def scope_branch_from_assigns(assigns) do
    scope_branch(assigns[:current_path], assigns[:current_branch], settings_branch(assigns))
  end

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
