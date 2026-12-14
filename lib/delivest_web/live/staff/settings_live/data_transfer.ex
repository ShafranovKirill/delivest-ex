defmodule DelivestWeb.Staff.SettingsLive.DataTransfer do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias DelivestWeb.StaffBranchPath
  alias DelivestWeb.Staff.DataSystemNavigation

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    if Identity.can?(staff, "admin") or
         editable_branches(staff, socket.assigns.staff_branches) != [] do
      {:ok, assign(socket, page_title: gettext("Data transfer"))}
    else
      {:ok,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> redirect(to: ~p"/staff/dashboard")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    staff = socket.assigns.current_staff
    branches = socket.assigns.staff_branches
    selected = Enum.find(branches, &(&1.slug == params["branch"]))

    if params["branch"] && is_nil(selected) do
      {:noreply,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> push_navigate(to: ~p"/staff/settings/data-transfer")}
    else
      editable = editable_branches(staff, branches)

      branch_target =
        case Enum.find(editable, &(&1.id == (selected && selected.id))) do
          nil when not is_nil(selected) ->
            nil

          nil ->
            case List.first(editable) do
              nil ->
                nil

              first ->
                StaffBranchPath.selection_path(
                  "/staff/branches/#{first.slug}/edit/snapshot",
                  "/staff/settings/data-transfer"
                )
            end

          branch ->
            "/staff/branches/#{branch.slug}/edit/snapshot"
        end

      {:noreply,
       assign(socket,
         settings_scope_branch: selected,
         branch_target: branch_target,
         franchise_snapshot?: Identity.can?(staff, "admin")
       )}
    end
  end

  defp editable_branches(staff, branches) do
    if Identity.can?(staff, "branches.read") and Identity.can?(staff, "branches.update") do
      Enum.filter(branches, &(Identity.authorize(staff, "branches.update", &1.id) == :ok))
    else
      []
    end
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      title={gettext("Data transfer")}
    />
    """
  end

  @impl true
  def render(assigns) do
    rows =
      [
        {"data-transfer-branch", gettext("Branch snapshot"),
         (assigns.settings_scope_branch && assigns.settings_scope_branch.name) ||
           gettext("Branch settings"), assigns.branch_target},
        {"data-transfer-franchise", gettext("Full instance backup"), gettext("All branches"),
         assigns.franchise_snapshot? && ~p"/staff/franchise/snapshot"}
      ]
      |> Enum.filter(fn {_, _, _, path} -> path end)

    assigns = assign(assigns, :transfers, rows)

    ~H"""
    <div id="data-transfer-content" class="space-y-6">
      <DataSystemNavigation.tabs
        active={:data_transfer}
        staff={@current_staff}
        scope_branch={@settings_scope_branch}
      />
      <.table id="data-transfer-directions" rows={@transfers}>
        <:col :let={{_, title, _, _}} label={gettext("Snapshot")}>{title}</:col>
        <:col :let={{_, _, scope, _}} label={gettext("Scope")}>{scope}</:col>
        <:action :let={{id, _, _, path}}>
          <.button id={id} navigate={path}>{if id == "data-transfer-branch",
            do: gettext("Open branch snapshot"),
            else: gettext("Back up or restore the entire instance")}</.button>
        </:action>
      </.table>
    </div>
    """
  end
end
