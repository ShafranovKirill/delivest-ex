defmodule DelivestWeb.Staff.BranchLive.Branches do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias DelivestWeb.Staff.BranchLive.Sections

  import DelivestWeb.Staff.FoundationComponents, only: [status_badge: 1]

  @impl true
  def mount(_params, _session, socket), do: {:ok, load_branches(socket)}

  defp load_branches(socket) do
    staff = socket.assigns.current_staff

    if Sections.list_access?(staff) do
      branches = Identity.list_branch_for_staff(staff, preload: [:info])

      assign(socket,
        branches: branches,
        page_title: gettext("Settings for branches")
      )
    else
      socket
      |> put_flash(:error, gettext("Permission denied"))
      |> redirect(to: ~p"/staff/branches/select")
    end
  end

  @impl true
  def handle_info(event, socket) when event in [:role_updated, :staff_updated] do
    {:noreply, load_branches(socket)}
  end

  def staff_back_item(_assigns) do
    path = ~p"/staff/settings"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar
      compact={assigns[:compact_settings_header] || false}
      id="branches-toolbar"
      more_icon_only
    >
      <:more_actions :if={Identity.can?(@current_staff, "branches.read")}>
        <.table_columns_menu
          id="branch-settings"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "column-0", label: gettext("Branch")},
            %{key: "column-1", label: gettext("Address")}
          ]}
        />
      </:more_actions>
      <:primary_action :if={
        Identity.can?(@current_staff, "branches.read") and
          Identity.can?(@current_staff, "branches.create")
      }>
        <.button
          variant="primary"
          id="create-branch"
          navigate={~p"/staff/branches/new"}
          class="staff-button-sm"
        >
          {gettext("Create Branch")}
        </.button>
      </:primary_action>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="branch-settings-list" class="space-y-6">
      <.table
        id="branch-settings"
        show_column_chooser={false}
        rows={@branches}
        row_id={&"branch-card-#{&1.id}"}
      >
        <:col :let={branch} label={gettext("Branch")}>
          <span class="font-medium">{branch.name}</span>
          <.status_badge
            :if={Identity.can?(@current_staff, "branches.read") and !branch.is_active}
            id={"branch-status-#{branch.id}"}
            tone={:error}
            label={gettext("Branch is not active")}
            class="ml-2"
          />
        </:col>
        <:col
          :let={branch}
          :if={Identity.can?(@current_staff, "branches.read")}
          label={gettext("Address")}
        >
          {branch_address(branch.info)}
        </:col>
        <:action :let={branch}>
          <.button
            :if={Sections.overview_access?(@current_staff)}
            variant="outline"
            id={"branch-edit-#{branch.id}"}
            navigate={~p"/staff/branches/#{branch.slug}/edit"}
            class="staff-button-sm"
          >{gettext("Settings")}</.button>
        </:action>
      </.table>
      <.empty_state :if={@branches == []} title={gettext("No results")} />
    </div>
    """
  end

  defp branch_address(nil), do: "—"

  defp branch_address(info) do
    case Enum.reject([info.city, info.address], &(&1 in [nil, ""])) do
      [] -> "—"
      address -> Enum.join(address, ", ")
    end
  end
end
