defmodule DelivestWeb.Staff.IntegrationLive.Index do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents, only: [status_badge: 1]

  alias Delivest.Identity
  alias Delivest.Integrations.{Crm, StaffAccess}
  alias Delivest.Integrations.Crm.BranchSettings
  alias DelivestWeb.Staff.IntegrationLive.Presentation

  on_mount {DelivestWeb.Hooks.Permission, "integrations.read"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Integrations"),
       can_edit_shared: Identity.can?(socket.assigns.current_staff, "admin")
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    branches = Identity.list_branch_for_staff(socket.assigns.current_staff)

    branch =
      case params do
        %{"branch_slug" => slug} -> Enum.find(branches, &(&1.slug == slug))
        %{"branch" => slug} -> Enum.find(branches, &(&1.slug == slug))
        _ -> nil
      end

    if params["branch"] && is_nil(branch) do
      {:noreply,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> push_patch(to: ~p"/staff/integrations")}
    else
      assign_summary(socket, branches, branch)
    end
  end

  defp assign_summary(socket, _branches, branch) do
    context = Presentation.context(branch && branch.id)

    {:noreply,
     assign(socket,
       selected_branch: context.branch,
       states: provider_states(branch, context),
       blocked_providers:
         if(Identity.can?(socket.assigns.current_staff, "admin"),
           do: blocked_providers(),
           else: []
         ),
       network_states:
         if(branch,
           do: provider_states(nil, Presentation.context(nil)),
           else: provider_states(nil, context)
         ),
       routes_state: if(branch, do: routes_state(context), else: nil)
     )}
  end

  defp blocked_providers do
    permissions = StaffAccess.snapshot()

    for {provider, key} <- StaffAccess.providers(), permissions[provider] == false do
      {provider, key}
    end
  end

  defp provider_states(branch, context) do
    branch
    |> Presentation.providers()
    |> Enum.filter(&StaffAccess.allowed?/1)
    |> Map.new(&{&1, Presentation.state(&1, context)})
  end

  defp routes_state(context) do
    case BranchSettings.active_provider(context.crm) do
      nil -> nil
      provider -> if StaffAccess.allowed?(provider), do: Presentation.state(provider, context)
    end
  end

  defp provider_path(branch, :frontpad), do: ~p"/staff/b/#{branch}/integrations/frontpad"
  defp provider_path(branch, :iiko), do: ~p"/staff/b/#{branch}/integrations/iiko"
  defp provider_path(branch, :rkeeper), do: ~p"/staff/b/#{branch}/integrations/rkeeper"
  defp provider_path(branch, _provider), do: ~p"/staff/b/#{branch}/integrations"

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      title={gettext("Integrations")}
      subtitle={
        if @selected_branch,
          do: gettext("Branch: %{name}", name: @selected_branch.name),
          else: gettext("All branches")
      }
    >
      <:actions :if={@selected_branch && Identity.can?(@current_staff, "orders.update")}>
        <.button
          id="integration-recovery"
          navigate={~p"/staff/b/#{@selected_branch}/integrations/recovery"}
        >
          {gettext("Review blocked deliveries")}
        </.button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        network_rows:
          network_rows(assigns.network_states, assigns.can_edit_shared, assigns.selected_branch),
        branch_rows: branch_rows(assigns.selected_branch, assigns.states, assigns.routes_state)
      )

    ~H"""
    <div class="space-y-6">
      <section class="space-y-3" aria-labelledby="integration-network-heading">
        <h2 id="integration-network-heading" class="text-lg font-semibold">
          {gettext("All branches")}
        </h2>
        <.provider_table id="network-integrations" rows={@network_rows} />
      </section>
      <section
        :if={@blocked_providers != []}
        class="space-y-2"
        aria-labelledby="blocked-providers-heading"
      >
        <h2 id="blocked-providers-heading" class="font-semibold">
          {gettext("Disabled across the network")}
        </h2>
        <ul>
          <li :for={{provider, key} <- @blocked_providers}>
            <.link navigate={~p"/staff/settings/features?#{%{feature: key}}"} class="link">
              {DelivestWeb.StaffNav.integration_entry(provider, @current_staff, @selected_branch).label}
            </.link>
          </li>
        </ul>
      </section>
      <section :if={@selected_branch} class="space-y-3" aria-labelledby="integration-selected-branch">
        <h2 id="integration-selected-branch" class="text-lg font-semibold">
          {gettext("Branch: %{name}", name: @selected_branch.name)}
        </h2>
        <.provider_table id="branch-integrations" rows={@branch_rows} />
      </section>
    </div>
    """
  end

  defp network_rows(states, editable?, branch) do
    providers = [
      {:yandex_ads, "yandex-ads", gettext("Yandex Direct and Metrika"),
       ~p"/staff/integrations/yandex-ads"},
      {:zvonok, "zvonok", "Zvonok", shared_provider_path(branch, :zvonok)},
      {:dadata, "dadata", "DaData", shared_provider_path(branch, :dadata)},
      {:yookassa, "yookassa", "ЮKassa", shared_provider_path(branch, :yookassa)},
      {:yandex_eda, "yandex-eda-shared", "Яндекс Еда", ~p"/staff/integrations/yandex-eda"}
    ]

    states =
      if StaffAccess.allowed?(:yandex_ads) do
        %{enabled: enabled?} = Delivest.Integrations.YandexAds.get_settings()

        Map.put(states, :yandex_ads, %{configuration: if(enabled?, do: :enabled, else: :disabled)})
      else
        states
      end

    for {provider, id, title, path} <- providers, Map.has_key?(states, provider) do
      {id, title, Map.fetch!(states, provider), editable? && path}
    end
  end

  defp shared_provider_path(nil, :zvonok), do: ~p"/staff/integrations/zvonok"
  defp shared_provider_path(branch, :zvonok), do: ~p"/staff/b/#{branch}/integrations/zvonok"
  defp shared_provider_path(nil, :dadata), do: ~p"/staff/integrations/dadata"
  defp shared_provider_path(branch, :dadata), do: ~p"/staff/b/#{branch}/integrations/dadata"
  defp shared_provider_path(nil, :yookassa), do: ~p"/staff/integrations/yookassa"
  defp shared_provider_path(branch, :yookassa), do: ~p"/staff/b/#{branch}/integrations/yookassa"

  defp branch_rows(nil, _states, _route_state), do: []

  defp branch_rows(branch, states, route_state) do
    configured = [
      {:vk_ads, "vk-ads", gettext("VK Реклама / Top.Mail.Ru"), vk_ads_state(branch),
       ~p"/staff/b/#{branch}/integrations/vk-ads"},
      {:ycart, "ycart", gettext("YCart"), ycart_state(branch),
       ~p"/staff/b/#{branch}/integrations/ycart"}
    ]

    local =
      for {provider, id, title, state, path} <- configured,
          StaffAccess.allowed?(provider),
          do: {id, title, state, path}

    providers =
      [
        {:yandex_eda, "yandex-eda", "Яндекс Еда", ~p"/staff/b/#{branch}/integrations/yandex-eda"},
        {:atol, "fiscal", "АТОЛ Онлайн", ~p"/staff/b/#{branch}/integrations/fiscal"},
        {:yandex_delivery, "yandex-delivery", gettext("Yandex Delivery"),
         ~p"/staff/b/#{branch}/integrations/yandex-delivery"}
      ] ++
        Enum.map(Crm.providers(), fn {provider, name} ->
          {provider, to_string(provider), name, provider_path(branch, provider)}
        end)

    local ++
      [
        {"routes", gettext("Order routes"), route_state,
         ~p"/staff/b/#{branch}/integrations/routes"}
      ] ++
      for {provider, id, title, path} <- providers, Map.has_key?(states, provider) do
        {id, title, Map.fetch!(states, provider), path}
      end
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true

  defp provider_table(assigns) do
    ~H"""
    <.table id={@id} rows={@rows} empty_title={gettext("No integrations")}>
      <:col :let={{id, title, _, path}} label={gettext("Integration")}>
        <.link :if={path} id={"integration-#{id}"} navigate={path} class="font-medium">{title}</.link>
        <span :if={!path} id={"integration-#{id}"} class="font-medium">{title}</span>
      </:col>
      <:col :let={{_, _, state, _}} label={gettext("Settings")}>
        {get_in(state, [:credentials, :text]) || "—"}
      </:col>
      <:col :let={{id, _, state, _}} label={gettext("Availability")}>
        <.status_badge
          id={"integration-#{id}-state"}
          label={
            if integration_connected?(state), do: gettext("Connected"), else: gettext("Not connected")
          }
          tone={if integration_connected?(state), do: :success, else: :muted}
        />
      </:col>
      <:col :let={{_, _, state, _}} label={gettext("Connection")}>
        {get_in(state, [:connection, :text]) || "—"}
      </:col>
    </.table>
    """
  end

  defp integration_connected?(%{configuration: :enabled}), do: true

  defp integration_connected?(%{main: main})
       when main in [:enabled, :partial, :attention, :unchecked, :error],
       do: true

  defp integration_connected?(_state), do: false

  defp ycart_state(branch) do
    settings = branch.info && branch.info.ycart_settings
    %{configuration: if(settings && settings.enabled, do: :enabled, else: :disabled)}
  end

  defp vk_ads_state(branch) do
    config =
      Delivest.Identity.Branch.VkAdsSettings.public_config(branch.info && branch.info.vk_ads)

    %{configuration: if(config.enabled, do: :enabled, else: :disabled)}
  end
end
