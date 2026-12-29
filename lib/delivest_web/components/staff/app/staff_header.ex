defmodule DelivestWeb.StaffHeader do
  use DelivestWeb, :html

  attr :current_staff, :map, default: nil
  attr :current_branch, :map, default: nil
  attr :network_working_branch, :map, default: nil
  attr :staff_branches, :list, default: []
  attr :current_path, :string, default: nil
  attr :current_uri, :string, default: nil
  attr :settings_branch, :any, default: nil
  attr :page_title, :string, default: nil
  attr :group_title, :string, default: nil
  attr :workspace, :boolean, default: false
  attr :page_header, :any, default: nil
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
        {render_slot(@compact_actions)}
      </div>
      <.link
        :for={back <- @back_link}
        navigate={back.to}
        class="staff-button staff-icon-button staff-header-back"
        aria-label={back.label}
        title={back.label}
      >
        <.icon name="hero-arrow-left" class="size-5" />
        <span class="staff-header-back-long">{back.label}</span>
        <span class="staff-header-back-short">{gettext("Back")}</span>
      </.link>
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
          <.icon name="hero-globe-alt" class="size-4 text-base-content/70" />
          <span class="truncate">{gettext("Entire network")}</span>
        </div>
        <DelivestWeb.BranchSwitcher.branch_switcher
          :if={!DelivestWeb.StaffNav.network_report_path?(@current_path)}
          current_branch={@switcher_branch}
          branches={@staff_branches}
          section={DelivestWeb.StaffBranchPath.section(@current_path)}
          from={@current_uri || @current_path}
          aggregate={
            @current_path in ~w(/staff/dashboard /staff/statistics /staff/analytics/channels /staff/analytics/sources /staff/analytics/funnel /staff/analytics/customers /staff/analytics/comparison /staff/analytics/advertising)
          }
          aggregate_label={if(@current_path == "/staff/dashboard", do: gettext("All branches"))}
        />
        <.link
          :if={DelivestWeb.StaffNav.network_report_path?(@current_path) && @network_working_branch}
          id="header-network-return"
          navigate={DelivestWeb.StaffBranchPath.home(@network_working_branch)}
          class="staff-button truncate"
          title={gettext("Branch overview")}
        >
          <span class="truncate">{@network_working_branch.name}</span>
        </.link>
      </div>
      <h1
        id="staff-header-page-title"
        title={@page_title}
        class="min-w-0 font-semibold text-base-content truncate"
      >
        <%= if @title_content == [] do %>
          <span class={@group_title && "staff-title-page"}>{@page_title || gettext("Dashboard")}</span>
          <span :if={@group_title} class="staff-title-group">{@group_title}</span>
        <% else %>
          {render_slot(@title_content)}
        <% end %>
      </h1>
      <div :if={@action != []} id="staff-header-page-actions">{render_slot(@action)}</div>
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
      <div :if={@navigation != []} id="staff-header-navigation">{render_slot(@navigation)}</div>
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

  def group_title(entries, menu_items, page, action)
      when page in [
             :products,
             :stops,
             :categories,
             :modifiers,
             :tags,
             :collections,
             :popular,
             :suggested
           ] and action not in [:new, :edit] do
    entries
    |> List.wrap()
    |> Enum.flat_map(& &1.entries)
    |> Enum.find_value(fn
      %{id: :menu, label: label} when length(menu_items) > 1 -> label
      _ -> nil
    end)
  end

  def group_title(_entries, _menu_items, _page, _action), do: nil

  def network_working_branch(staff, path) do
    if DelivestWeb.StaffNav.network_report_path?(path) do
      case DelivestWeb.Hooks.StaffActiveBranch.preferred_or_only(staff) do
        {:ok, branch} -> branch
        _ -> nil
      end
    end
  end

  def header_page_title(menu_items, page_title, page, action)
      when page in [:products, :stops] and action not in [:new, :edit] do
    Enum.find_value(menu_items, fn item -> if item.id == page, do: item.label end) || page_title
  end

  def header_page_title(_entries, page_title, _page, _action), do: page_title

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
