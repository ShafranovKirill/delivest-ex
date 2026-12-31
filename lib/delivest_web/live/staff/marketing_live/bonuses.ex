defmodule DelivestWeb.Staff.MarketingLive.Bonuses do
  use DelivestWeb, :live_view

  alias Delivest.{Gateway, Identity}
  alias DelivestWeb.Staff.MarketingLive.Navigation
  alias DelivestWeb.Hooks.StaffActiveBranch

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    branches =
      socket.assigns.staff_branches
      |> Identity.prepare_branch_navigation()
      |> Enum.filter(fn branch ->
        Identity.authorize(staff, "promotions.read", branch.id) == :ok and
          Gateway.own?(branch, :loyalty)
      end)

    if Identity.can?(staff, "franchise.update") or branches != [] do
      {:ok,
       socket
       |> assign(
         page_title: gettext("Bonuses"),
         current_branch: nil,
         navigation_branch: nil,
         bonus_branches: branches
       )
       |> Navigation.attach_refresh(:loyalty)}
    else
      {:ok, redirect(socket, to: ~p"/staff/branches/select")}
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    navigation_branch = StaffActiveBranch.for_params(socket.assigns, params)

    {:noreply,
     socket
     |> assign(navigation_branch: navigation_branch)
     |> Navigation.refresh_links(:loyalty)}
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      navigation_label={gettext("Marketing areas")}
      subtitle={gettext("Common bonus rules and branch settings.")}
    >
      <:actions :if={Identity.can?(@current_staff, "franchise.update")}>
        <.button
          variant="primary"
          type="submit"
          form="common-bonuses-form"
          data-staff-save="edit"
          phx-disable-with={gettext("Saving...")}
        >
          {gettext("Save common settings")}
        </.button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="bonuses-page" class="space-y-6">
      <Navigation.navigation
        staff={@current_staff}
        branches={@staff_branches}
        links={@marketing_branch_links}
        branch={@navigation_branch}
        active={:loyalty}
        part={:branches}
      />

      <.live_component
        module={DelivestWeb.Staff.MarketingLive.BonusSettingsComponent}
        id="global-bonuses"
        current_staff={@current_staff}
      />

      <section id="branch-bonuses" class="space-y-3">
        <h2 class="text-lg font-semibold">{gettext("Branch bonus settings")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext("Choose an available branch to manage its bonus program and reward products.")}
        </p>
        <.table
          id="bonus-branches"
          rows={@bonus_branches}
          empty_title={gettext("No branches available")}
        >
          <:col :let={branch} label={gettext("Branch")}>
            <.link id={"bonus-branch-#{branch.id}"} navigate={~p"/staff/b/#{branch}/loyalty"}>
              {branch.name}
            </.link>
          </:col>
        </.table>
      </section>
    </div>
    """
  end
end
