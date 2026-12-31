defmodule DelivestWeb.Hooks.StaffPath do
  import Phoenix.Component
  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> attach_hook(:set_current_path, :handle_params, &set_current_path/3)
     |> attach_hook(:refresh_staff_navigation, :handle_info, &refresh_navigation/2)}
  end

  defp refresh_navigation(message, socket)
       when message in [:staff_updated, :role_updated] do
    refresh_navigation_for_staff(socket, socket.assigns.current_staff)
  end

  defp refresh_navigation(_message, socket), do: {:cont, socket}

  defp refresh_navigation_for_staff(socket, staff) do
    socket = assign(socket, :current_staff, staff)
    old_working_id = socket.assigns[:working_branch] && socket.assigns.working_branch.id

    branches =
      Delivest.Identity.list_branch_for_staff(staff, preload: :info)

    explicit_branch =
      case Regex.run(~r{^/staff/b/([^/]+)(?:/|$)}, socket.assigns[:current_path] || "") do
        [_, slug] -> Enum.find(branches, &(&1.slug == slug))
        _ -> nil
      end

    working_branch =
      explicit_branch ||
        DelivestWeb.Hooks.StaffActiveBranch.working_branch(
          staff,
          branches
        )

    socket =
      socket
      |> assign(:navigation_allowed_branches, branches)
      |> assign(:working_branch, working_branch)

    socket =
      if DelivestWeb.StaffNav.network_report_path?(socket.assigns[:current_path]) or
           DelivestWeb.StaffNav.network_analytics_path?(socket.assigns[:current_path]),
         do: socket,
         else: assign(socket, :staff_branches, branches)

    socket =
      if DelivestWeb.StaffNav.network_report_path?(socket.assigns[:current_path]) do
        assign(socket, :current_branch, nil)
      else
        socket
        |> assign(:current_branch, working_branch)
        |> assign(:active_branch_id, working_branch && working_branch.id)
      end

    socket = socket |> prepare_navigation() |> DelivestWeb.Hooks.CommandPalette.refresh()

    path = socket.assigns[:current_path] || ""

    if old_working_id != (working_branch && working_branch.id) and
         not String.starts_with?(path, "/staff/b/") and
         path != "/staff/marketing" and
         not String.starts_with?(path, "/staff/branches") and
         not DelivestWeb.StaffNav.network_report_path?(path) do
      {:halt, redirect(socket, to: socket.assigns[:current_uri] || path)}
    else
      {:cont, socket}
    end
  end

  defp set_current_path(params, url, socket) do
    path = URI.parse(url).path
    stripped = DelivestWeb.StaffBranchPath.strip(path)

    page = page_for_route(stripped, params)

    socket =
      socket
      |> assign(:current_path, path)
      |> assign(
        :current_uri,
        URI.parse(url)
        |> then(fn uri -> uri.path <> if(uri.query, do: "?" <> uri.query, else: "") end)
      )
      |> assign(
        :current_page,
        page
      )
      |> prepare_navigation()
      |> DelivestWeb.Hooks.CommandPalette.refresh_if_branch_changed()

    {:cont, socket}
  end

  def prepare_navigation(socket) do
    assigns = socket.assigns
    path = assigns[:current_path]

    uri = URI.parse(assigns[:current_uri] || path || "")
    query = URI.decode_query(uri.query || "")

    path_slug =
      case Regex.run(~r{^/staff/(?:b|branches)/([^/]+)(?:/|$)}, path || "") do
        [_, slug] -> slug
        _ -> nil
      end

    query_slug =
      if String.starts_with?(path || "", "/staff/settings") or
           String.starts_with?(path || "", "/staff/marketing"),
         do: query["branch"]

    url_branch =
      Enum.find(assigns[:navigation_allowed_branches] || [], fn candidate ->
        candidate.slug == (path_slug || query_slug)
      end)

    branch =
      cond do
        DelivestWeb.StaffNav.network_report_path?(path) ->
          assigns[:working_branch]

        true ->
          url_branch || DelivestWeb.StaffHeader.navigation_branch_from_assigns(assigns)
      end

    branch = if branch, do: Delivest.Identity.prepare_branch_form(branch)

    entries =
      DelivestWeb.StaffNav.entries(
        assigns.current_staff,
        branch,
        if(branch, do: assigns[:current_branch] || branch)
      )

    local_entries =
      if is_nil(branch) or branch == assigns[:current_branch],
        do: entries,
        else: DelivestWeb.StaffNav.entries(assigns.current_staff, branch)

    settings_items = DelivestWeb.StaffNav.settings_entries(assigns.current_staff, branch)

    assign(socket, :prepared_staff_navigation, %{
      branch: branch,
      entries: entries,
      local_entries: local_entries,
      settings_items: settings_items
    })
  end

  def page_for_path(path) when is_binary(path) do
    uri = URI.parse(path)

    page_for_route(
      DelivestWeb.StaffBranchPath.strip(uri.path || ""),
      URI.decode_query(uri.query || "")
    )
  end

  def page_for_path(_), do: :unknown

  defp page_for_route(stripped, params) do
    cond do
      stripped == "/staff/marketing" -> marketing_section_page(params["section"])
      String.match?(stripped, ~r{^/staff/branches/[^/]+/edit(?:/|$)}) -> :settings
      true -> determine_page_by_path(stripped)
    end
  end

  @pages [
    {"/staff/network/money", :network_money},
    {"/staff/network/payments", :network_payments},
    {"/staff/network/refunds", :network_refunds},
    {"/staff/network/receipts", :network_receipts},
    {"/staff/network/delivery", :network_delivery},
    {"/staff/network/promotions", :network_promotions},
    {"/staff/network/loyalty", :network_loyalty},
    {"/staff/network/advertising", :network_advertising},
    {"/staff/network/cancellations", :network_cancellations},
    {"/staff/network/comparison", :network_comparison},
    {"/staff/network/products", :network_products},
    {"/staff/network/categories", :network_categories},
    {"/staff/network/customers", :network_customers},
    {"/staff/network/channels", :network_channels},
    {"/staff/network/sources", :network_sources},
    {"/staff/network/funnel", :network_funnel},
    {"/staff/network/orders", :network_orders},
    {"/staff/network/sales", :network_sales},
    {"/staff/network", :network_summary},
    {"/staff/dashboard", :dashboard},
    {"/staff/statistics", :statistics},
    {"/staff/analytics/advertising", :analytics_sources},
    {"/staff/analytics/channels", :analytics_channels},
    {"/staff/analytics/sources", :analytics_sources},
    {"/staff/analytics/funnel", :analytics_funnel},
    {"/staff/analytics/customers", :analytics_customers},
    {"/staff/analytics/comparison", :analytics_comparison},
    {"/staff/orders/new", :orders_new},
    {"/staff/orders", :orders},
    {"/staff/pos", :pos},
    {"/staff/kitchen", :kitchen},
    {"/staff/deliveries", :deliveries},
    {"/staff/couriers", :couriers},
    {"/staff/finance/payments", :settings},
    {"/staff/finance/transactions", :payments},
    {"/staff/finance/receipts", :receipts},
    {"/staff/categories", :categories},
    {"/staff/menu/popular", :popular},
    {"/staff/products/stops", :stops},
    {"/staff/products/collections", :collections},
    {"/staff/products/tags", :tags},
    {"/staff/products/suggested", :suggested},
    {"/staff/products", :products},
    {"/staff/stocks", :stocks},
    {"/staff/promotions", :promotions},
    {"/staff/loyalty", :loyalty},
    {"/staff/settings", :settings},
    {"/staff/delivery", :settings},
    {"/staff/branches/select", :branches_select},
    {"/staff/branches", :settings},
    {"/staff/clients", :clients},
    {"/staff/segments", :segments},
    {"/staff/marketing/bonuses", :loyalty},
    {"/staff/marketing", :marketing_policies},
    {"/staff/advertising-links", :advertising_links},
    {"/staff/employee", :employee},
    {"/staff/roles", :roles},
    {"/staff/franchise", :settings},
    {"/staff/integrations", :settings},
    {"/staff/diagnostics", :metrics},
    {"/staff/metrics", :metrics},
    {"/staff/logs", :logs}
  ]

  defp determine_page_by_path(path) when is_binary(path) do
    Enum.find_value(@pages, :unknown, fn {prefix, page} ->
      if String.starts_with?(path, prefix), do: page
    end)
  end

  defp marketing_section_page("stocks"), do: :stocks
  defp marketing_section_page("promotions"), do: :promotions
  defp marketing_section_page("loyalty"), do: :loyalty
  defp marketing_section_page("links"), do: :advertising_links
  defp marketing_section_page(_), do: :marketing
end
