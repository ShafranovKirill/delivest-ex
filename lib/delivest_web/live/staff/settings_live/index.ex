defmodule DelivestWeb.Staff.SettingsLive.Index do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents,
    only: [form_section: 1, status_badge: 1]

  alias Delivest.Availability
  alias Delivest.Features.{Registry, Settings}
  alias Delivest.Integrations.StaffAccess
  alias DelivestWeb.StaffNav
  alias DelivestWeb.Hooks.StaffActiveBranch

  @groups [
    {"delivery", ~w(couriers)},
    {"operations", ~w(kitchen product_import event_log)},
    {"marketing", ~w(segments notifications marketing_policies stocks promotions loyalty)},
    {"analytics",
     ~w(analytics_basic analytics_funnel analytics_extended analytics_links analytics_franchise)},
    {"integrations",
     ~w(yandex_ads yandex_browser yandex_conversions yandex_ecommerce yandex_feed yandex_costs)}
  ]

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    if Enum.any?(StaffNav.settings_entries(staff, nil), &(&1.id == :features)) do
      {:ok,
       assign(socket,
         page_title: gettext("Capabilities"),
         pending: nil,
         message: nil,
         groups: @groups
       )}
    else
      {:ok, redirect(socket, to: ~p"/staff/branches/select")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    staff = socket.assigns.current_staff

    branch =
      if params["feature"] && is_nil(params["branch"]),
        do: nil,
        else: StaffActiveBranch.for_params(socket.assigns, params)

    if params["branch"] && is_nil(branch) do
      {:noreply,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> push_navigate(to: ~p"/staff/settings")}
    else
      {:noreply,
       socket
       |> assign(pending: nil, selected_feature: params["feature"])
       |> assign_rows(staff, branch)}
    end
  end

  defp assign_rows(socket, staff, branch) do
    scope = if branch, do: {:branch, branch.id}, else: :franchise
    admin? = Settings.authorized?(staff)

    pages = StaffNav.catalog(staff, branch)

    feature_keys =
      @groups
      |> Enum.flat_map(&elem(&1, 1))
      |> Kernel.++(Enum.map(StaffAccess.providers(), &elem(&1, 1)))

    feature_rows =
      feature_keys
      |> Enum.filter(
        &(is_nil(socket.assigns.selected_feature) or &1 == socket.assigns.selected_feature)
      )
      |> Enum.map(&feature_row(&1, staff, scope, branch, pages))
      |> Enum.filter(fn row ->
        if integration_permission?(row.key),
          do: admin?,
          else: admin? or row.state == :enabled
      end)

    assign(socket,
      feature_rows: feature_rows,
      page_title:
        if(socket.assigns.selected_feature && feature_rows != [],
          do: hd(feature_rows).label,
          else: gettext("Capabilities")
        ),
      settings_scope_branch: branch,
      feature_admin?: admin?
    )
  end

  defp feature_row(key, staff, scope, branch, pages) do
    integration =
      Enum.find(StaffAccess.providers(), fn {_provider, feature} -> feature == key end)

    feature_scope = if integration, do: :franchise, else: scope
    dependencies = Registry.dependencies(key)
    availability = Availability.feature(key, feature_scope)

    blocked_by =
      Enum.filter(dependencies, &(not Availability.feature(&1, feature_scope).effective?))

    desired? =
      if integration, do: StaffAccess.allowed?(elem(integration, 0)), else: availability.desired?

    state =
      cond do
        integration && desired? -> :enabled
        integration -> :disabled
        availability.effective? -> :enabled
        desired? -> :attention
        true -> :disabled
      end

    entry =
      case integration do
        {provider, _feature} -> StaffNav.integration_entry(provider, staff, branch)
        nil -> StaffNav.feature_entry(key, staff, pages)
      end

    %{
      key: key,
      label: entry.label,
      description:
        if(integration,
          do: gettext("Controls access to this integration across all branches."),
          else: description(key)
        ),
      group: group(key),
      state: state,
      network?: feature_scope == :franchise,
      desired?: desired?,
      blocked_by: Enum.map(blocked_by, &StaffNav.feature_name/1),
      path:
        if(Delivest.Identity.can?(staff, "admin"),
          do: feature_path(key, branch, entry.path || integration_overview_path(branch)),
          else: entry.path
        )
    }
  end

  defp group(key) do
    Enum.find_value(@groups, "integrations", fn {id, features} ->
      if key in features, do: id
    end)
  end

  defp group_label("delivery"), do: gettext("Delivery")
  defp group_label("operations"), do: gettext("Operations")
  defp group_label("marketing"), do: gettext("Marketing")
  defp group_label("analytics"), do: gettext("Analytics and tracking")
  defp group_label("integrations"), do: gettext("Integrations")

  defp integration_overview_path(nil), do: ~p"/staff/integrations"
  defp integration_overview_path(branch), do: ~p"/staff/b/#{branch.slug}/integrations"

  defp feature_path("kitchen", branch, _) when not is_nil(branch),
    do: ~p"/staff/branches/#{branch.slug}/edit/kitchen"

  defp feature_path("couriers", nil, _), do: nil
  defp feature_path("couriers", branch, _), do: ~p"/staff/b/#{branch.slug}/delivery/couriers"
  defp feature_path("analytics_franchise", nil, _), do: ~p"/staff/statistics"

  defp feature_path("analytics_franchise", branch, _),
    do: ~p"/staff/b/#{branch.slug}/analytics/comparison"

  defp feature_path("analytics_links", branch, _) when not is_nil(branch),
    do: ~p"/staff/b/#{branch.slug}/advertising-links"

  defp feature_path("analytics_extended", branch, _) when not is_nil(branch),
    do: ~p"/staff/b/#{branch.slug}/analytics/channels"

  defp feature_path(key, branch, _)
       when key in ~w(analytics_funnel analytics_extended analytics_links) do
    if branch, do: ~p"/staff/b/#{branch.slug}/analytics/funnel", else: ~p"/staff/statistics"
  end

  defp feature_path("segments", _, _), do: ~p"/staff/segments"
  defp feature_path("marketing_policies", _, _), do: ~p"/staff/marketing/policies"
  defp feature_path("notifications", _, _), do: ~p"/staff/marketing"

  defp feature_path(_, _, path), do: path

  defp settings_available?(row),
    do: row.state == :enabled or (row.key in ["couriers", "kitchen"] and not row.network?)

  defp integration_permission?(key),
    do: Enum.any?(StaffAccess.providers(), fn {_provider, feature} -> feature == key end)

  defp feature_label(key, staff) do
    case Enum.find(StaffAccess.providers(), fn {_provider, feature} -> feature == key end) do
      {provider, _feature} -> StaffNav.integration_entry(provider, staff, nil).label
      nil -> StaffNav.feature_name(key)
    end
  end

  defp description("couriers"),
    do: gettext("Manage your own couriers. Order history is preserved when disabled.")

  defp description("product_import"), do: gettext("Import products from a file.")
  defp description("event_log"), do: gettext("View event and application logs.")
  defp description("analytics_basic"), do: gettext("View sales statistics.")
  defp description("stocks"), do: gettext("Show campaign banners.")
  defp description("promotions"), do: gettext("Apply discounts and promotion codes.")
  defp description("loyalty"), do: gettext("Award and redeem loyalty points.")
  defp description("kitchen"), do: gettext("Show the kitchen order display.")

  defp description("segments"), do: gettext("Group customers by conditions and order history.")
  defp description("notifications"), do: gettext("Send optional customer notifications.")
  defp description("marketing_policies"), do: gettext("Automate offers for customer groups.")

  defp description("analytics_funnel"),
    do: gettext("Track the path from viewing the menu to placing an order.")

  defp description("analytics_extended"), do: gettext("Additional sales and customer reports.")

  defp description("analytics_links"),
    do: gettext("Track advertising sources and orders from advertising links.")

  defp description("analytics_franchise"),
    do: gettext("Compare branches using extended analytics.")

  defp description("yandex_ads"), do: gettext("Connect Yandex Direct and Metrika data.")
  defp description(_), do: gettext("Optional integration capability.")

  @impl true
  def handle_event("toggle", %{"feature" => key}, socket) do
    scope = if integration_permission?(key), do: :franchise, else: scope(socket)
    row = Enum.find(socket.assigns.feature_rows, &(&1.key == key))

    if row && !(row.network? && socket.assigns.settings_scope_branch) &&
         Settings.authorized?(socket.assigns.current_staff) do
      if row.desired? do
        case Settings.preview(socket.assigns.current_staff, key, scope) do
          {:ok, preview} ->
            {:noreply, assign(socket, pending: {key, scope, :disable, preview}, message: nil)}

          _ ->
            {:noreply, denied(socket)}
        end
      else
        {:noreply, save(socket, key, scope, true, nil)}
      end
    else
      {:noreply, denied(socket)}
    end
  end

  def handle_event(
        "confirm_enable",
        _,
        %{assigns: %{pending: {key, scope, :enable, preview}}} = socket
      ),
      do: {:noreply, save(socket, key, scope, true, preview)}

  def handle_event(
        "confirm_disable",
        _,
        %{assigns: %{pending: {key, scope, :disable, preview}}} = socket
      ),
      do: {:noreply, save(socket, key, scope, false, preview)}

  def handle_event("cancel_change", _, socket), do: {:noreply, assign(socket, pending: nil)}
  def handle_event(_, _, socket), do: {:noreply, denied(socket)}

  defp scope(socket) do
    case socket.assigns.settings_scope_branch do
      nil -> :franchise
      branch -> {:branch, branch.id}
    end
  end

  defp denied(socket) do
    socket
    |> assign(pending: nil, message: gettext("Permission denied"))
    |> reload_rows()
  end

  defp save(socket, key, scope, enabled, confirmation) do
    valid_scope? =
      if integration_permission?(key), do: scope == :franchise, else: scope == scope(socket)

    if valid_scope? and Registry.known?(key) do
      case Settings.configure(socket.assigns.current_staff, key, scope, enabled, confirmation) do
        {:ok, _} ->
          socket |> assign(pending: nil, message: gettext("Settings saved")) |> reload_rows()

        {:error, {:activation_required, preview}} ->
          socket |> reload_rows() |> assign(pending: {key, scope, :enable, preview}, message: nil)

        {:error, {:confirmation_required, preview}} ->
          socket
          |> reload_rows()
          |> assign(
            pending: {key, scope, :disable, preview},
            message: gettext("Settings changed. Review and confirm again.")
          )

        _ ->
          denied(socket)
      end
    else
      denied(socket)
    end
  end

  defp reload_rows(socket) do
    assign_rows(
      socket,
      socket.assigns.current_staff,
      socket.assigns.settings_scope_branch
    )
  end

  def staff_back_item(assigns) do
    path = if assigns.selected_feature, do: capabilities_path(assigns.settings_scope_branch)
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  defp capabilities_path(nil), do: ~p"/staff/settings/features"
  defp capabilities_path(branch), do: ~p"/staff/settings/features?#{%{branch: branch.slug}}"

  defp feature_details_path(nil, key), do: ~p"/staff/settings/features?#{%{feature: key}}"

  defp feature_details_path(branch, key),
    do: ~p"/staff/settings/features?#{%{branch: branch.slug, feature: key}}"

  defp feature_confirmation(%{pending: {key, scope, action, impact}} = assigns) do
    feature = feature_label(key, assigns.staff)
    enable? = action == :enable
    integration? = integration_permission?(key)

    explanation =
      case {action, integration?} do
        {:enable, true} ->
          gettext("The integration will appear in the admin interface across the network.")

        {:enable, false} ->
          gettext("The following capabilities will be enabled for the network: %{features}.",
            features: Enum.map_join(impact.features, ", ", &feature_label(&1, assigns.staff))
          )

        {:disable, true} ->
          gettext(
            "The integration will be hidden in the admin interface. Existing connection activity will continue."
          )

        {:disable, false} ->
          gettext("Disable %{feature}? New optional work will stop. Existing data is preserved.",
            feature: feature
          )
      end

    message =
      [
        if(scope == :franchise,
          do: gettext("Scope: network"),
          else: gettext("Scope: %{branch}", branch: assigns.branch.name)
        ),
        explanation,
        if(enable? && impact.branches != [],
          do:
            gettext(
              "Previously enabled branches will resume using these capabilities: %{branches}.",
              branches: Enum.map_join(impact.branches, ", ", & &1.name)
            )
        ),
        if(!enable? && scope == :franchise,
          do: gettext("This change affects all branches in the network.")
        ),
        if(!enable? && key == "couriers",
          do: gettext("Existing courier assignments remain available until completion.")
        ),
        if(!enable? && impact.features != [],
          do:
            gettext("Also disabled: %{features}",
              features: Enum.map_join(impact.features, ", ", &feature_label(&1, assigns.staff))
            )
        )
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n\n")

    assigns = assign(assigns, feature: feature, enable?: enable?, message: message)

    ~H"""
    <DelivestWeb.Staff.Confirmation.dialog
      id="feature-confirmation"
      focus_return_id={"feature-toggle-#{elem(@pending, 0)}"}
      backdrop_dismiss
      role="alertdialog"
      title={
        if @enable?,
          do: gettext("Enable «%{feature}»?", feature: @feature),
          else: gettext("Disable «%{feature}»?", feature: @feature)
      }
      message={@message}
      action={if @enable?, do: gettext("Enable"), else: gettext("Disable")}
      cancel={gettext("Cancel")}
      action_event={if @enable?, do: "confirm_enable", else: "confirm_disable"}
      stay_event="cancel_change"
      danger={!@enable?}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="settings-content" class="space-y-5">
      <section id="settings-features" class="space-y-4">
        <div :if={!@selected_feature}>
          <p class="text-sm text-base-content/70">
            {gettext(
              "Enable the functions your service needs, then open each section to configure it."
            )}
          </p>
        </div>
        <p class="text-sm text-base-content/60">
          {if @settings_scope_branch,
            do:
              gettext(
                "Choose capabilities for this branch. If activation also changes network settings, you will see the affected capabilities before confirming."
              ),
            else:
              gettext("Changes apply across the network. Enabled branches may resume optional work.")}
        </p>
        <p :if={@message} role="status" class="staff-alert staff-alert-info text-sm">{@message}</p>
        <p :if={@selected_feature && @feature_rows == []}>
          {gettext("This capability is unavailable.")}
        </p>
        <.feature_confirmation
          :if={@pending && @feature_admin?}
          pending={@pending}
          staff={@current_staff}
          branch={@settings_scope_branch}
        />
        <.form_section
          :for={{group_id, _features} <- @groups}
          :if={Enum.any?(@feature_rows, &(&1.group == group_id))}
          id={"settings-group-#{group_id}"}
          title={group_label(group_id)}
        >
          <.table
            id={"settings-features-#{group_id}"}
            rows={Enum.filter(@feature_rows, &(&1.group == group_id))}
            row_id={&"feature-#{&1.key}"}
          >
            <:col :let={row} label={gettext("Feature")}>
              <div class="min-w-0 max-w-md whitespace-normal text-left">
                <p class="font-medium">{row.label}</p>
                <p class="text-xs font-medium">
                  {if row.network?, do: gettext("Scope: network"), else: @settings_scope_branch.name}
                </p>
                <p class="text-xs text-base-content/70">{row.description}</p>
              </div>
            </:col>
            <:col :let={row} label={gettext("Desired state")}>
              <button
                :if={@feature_admin? && !(row.network? && @settings_scope_branch)}
                id={"feature-toggle-#{row.key}"}
                type="button"
                role="switch"
                aria-label={row.label}
                aria-checked={to_string(row.desired?)}
                phx-click="toggle"
                phx-value-feature={row.key}
                data-slot="switch"
              >
                <span data-slot="switch-thumb" />
              </button>
              <.link
                :if={@feature_admin? && row.network? && @settings_scope_branch}
                id={"feature-network-#{row.key}"}
                navigate={~p"/staff/settings/features?#{%{feature: row.key}}"}
                class="link"
              >{gettext("Configure for all branches")}</.link>
              <span :if={!@feature_admin? || (row.network? && @settings_scope_branch)}>{if row.desired?,
                do: gettext("Enabled"),
                else: gettext("Disabled")}</span>
            </:col>
            <:col :let={row} label={gettext("Actual state")}>
              <.status_badge
                id={"feature-state-#{row.key}"}
                label={feature_state_label(row.state)}
                tone={feature_state_tone(row.state)}
              />
            </:col>
            <:col :let={row} label={gettext("Reason")}>
              <span class="whitespace-normal text-base-content/70">
                {cond do
                  row.blocked_by != [] ->
                    gettext("Required features are disabled: %{names}",
                      names: Enum.join(row.blocked_by, ", ")
                    )

                  row.state == :attention ->
                    gettext("Enabled here, but unavailable at the network level.")

                  true ->
                    "—"
                end}
              </span>
            </:col>
            <:action :let={row}>
              <.button
                :if={row.path && settings_available?(row)}
                variant="outline"
                navigate={row.path}
                class="staff-button-sm"
              >
                {gettext("Open settings")}
              </.button>
              <.button
                :if={!@selected_feature && !settings_available?(row)}
                variant="outline"
                navigate={
                  feature_details_path(
                    if(row.network?, do: nil, else: @settings_scope_branch),
                    row.key
                  )
                }
                class="staff-button-sm"
              >
                {gettext("Availability and dependencies")}
              </.button>
              <span
                :if={row.key == "couriers" && is_nil(row.path)}
                class="text-xs text-base-content/70"
              >
                {gettext("Select a branch to configure couriers.")}
              </span>
            </:action>
          </.table>
        </.form_section>
      </section>
    </div>
    """
  end

  defp feature_state_label(:enabled), do: gettext("Enabled")
  defp feature_state_label(:disabled), do: gettext("Disabled")
  defp feature_state_label(:attention), do: gettext("Needs attention")

  defp feature_state_tone(:enabled), do: :success
  defp feature_state_tone(:disabled), do: :muted
  defp feature_state_tone(:attention), do: :warning
end
