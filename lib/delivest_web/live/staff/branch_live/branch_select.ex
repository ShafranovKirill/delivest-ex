defmodule DelivestWeb.Staff.BranchLive.BranchSelect do
  use DelivestWeb, :live_view

  alias Delivest.{Features, Identity}
  alias Delivest.Analytics.Reports
  alias Delivest.Oms.Kitchen

  alias DelivestWeb.{KitchenAccess, StaffBranchPath}

  @impl true
  def mount(params, _session, socket) do
    socket = load_choices(socket, params)
    working = socket.assigns[:working_branch]

    entry =
      Enum.find(socket.assigns.entries, fn %{branch: branch, kitchen?: available?} ->
        (available? and working) && branch.id == working.id
      end)

    destination =
      cond do
        is_nil(entry) ->
          nil

        socket.assigns.from ->
          case StaffBranchPath.selection_destination(socket.assigns.from, entry.branch.slug) do
            {:ok, path} -> path
            _ -> nil
          end

        socket.assigns.to ->
          "/staff/b/#{entry.branch.slug}" <> socket.assigns.to

        true ->
          nil
      end

    {:ok, if(destination, do: redirect(socket, to: destination), else: socket)}
  end

  defp load_choices(socket, params) do
    staff = socket.assigns[:current_staff]
    to = if StaffBranchPath.valid_section?(params["to"]), do: params["to"]
    kitchen_only? = Kitchen.account?(staff)

    intent = StaffBranchPath.selection_intent(params["from"], params["return_to"])

    {from, return_to} =
      case intent do
        {:ok, %{source: source, return_to: return_to}} -> {source, return_to}
        :error -> {nil, nil}
      end

    to = if(from, do: nil, else: to)

    branches = Identity.list_branch_for_staff(staff, preload: :info)
    feature = from |> StaffBranchPath.selection_report_section() |> Reports.feature_for_tab()

    enabled_ids =
      if feature, do: Features.enabled_branches(feature, Enum.map(branches, & &1.id))

    entries =
      branches
      |> Enum.filter(&(is_nil(enabled_ids) or MapSet.member?(enabled_ids, &1.id)))
      |> Enum.map(fn branch ->
        %{
          branch: branch,
          kitchen?: not kitchen_only? or KitchenAccess.available?(staff, branch)
        }
      end)

    navigation_branch = chooser_navigation_branch(entries, from)
    navigation_path = chooser_navigation_path(from, to, navigation_branch)

    chooser_navigation_entries =
      if navigation_path,
        do: DelivestWeb.StaffNav.entries(staff, navigation_branch),
        else: []

    assign(socket,
      entries: entries,
      page_title: gettext("Select a branch"),
      kitchen_only?: kitchen_only?,
      available?: Enum.any?(entries, & &1.kitchen?),
      to: to,
      from: from,
      return_to: return_to,
      chooser_navigation_path: navigation_path,
      chooser_navigation_branch: navigation_branch,
      chooser_navigation_entries: chooser_navigation_entries,
      chooser_settings_items: DelivestWeb.StaffNav.settings_entries(staff, navigation_branch)
    )
  end

  @impl true
  def handle_info(event, socket) when event in [:role_updated, :staff_updated] do
    params = %{
      "to" => socket.assigns.to,
      "from" => socket.assigns.from,
      "return_to" => socket.assigns.return_to
    }

    {:noreply, load_choices(socket, params)}
  end

  def staff_back_item(assigns) do
    path = assigns.return_to
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.branch_choices
      entries={@entries}
      kitchen_only?={@kitchen_only?}
      available?={@available?}
      to={@to}
      from={@from}
    />
    """
  end

  attr :entries, :list, required: true
  attr :kitchen_only?, :boolean, required: true
  attr :available?, :boolean, required: true
  attr :to, :string, default: nil
  attr :from, :string, default: nil

  defp branch_choices(assigns) do
    ~H"""
    <div id="branch-select-page" class="max-w-4xl space-y-4">
      <div
        :if={@kitchen_only?}
        id="branch-select-kitchen-note"
        class="staff-alert staff-alert-neutral"
      >
        <.icon name="hero-information-circle" class="size-4 shrink-0" />
        <p>
          {gettext(
            "You work in the kitchen. A branch opens only when its kitchen is on and works in the app."
          )}
        </p>
      </div>

      <div :if={@entries != []} data-slot="table-container" class="staff-card overflow-x-auto">
        <table id="branch-select-table" class="staff-table">
          <thead>
            <tr>
              <th scope="col">{gettext("Branch")}</th>
              <th scope="col" class="hidden sm:table-cell">{gettext("Address")}</th>
              <th scope="col"><span class="sr-only">{gettext("Actions")}</span></th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={%{branch: branch, kitchen?: available?} <- @entries}
              id={
                if(available?,
                  do: "branch-select-card-#{branch.id}",
                  else: "branch-select-disabled-#{branch.id}"
                )
              }
            >
              <th scope="row" class="font-medium">
                <span id={"branch-select-title-#{branch.id}"}>{branch.name}</span>
                <p :if={branch.info && branch.info.address} class="staff-muted mt-1 text-xs sm:hidden">
                  {branch.info.address}
                </p>
                <p :if={!available?} class="mt-1 text-xs text-error">
                  {KitchenAccess.message(branch)}
                </p>
              </th>
              <td class="staff-muted hidden sm:table-cell">
                {(branch.info && branch.info.address) || "—"}
              </td>
              <td class="text-right">
                <.button
                  :if={available?}
                  variant="outline"
                  id={"branch-select-go-#{branch.id}"}
                  href={select_path(branch, @to, @from)}
                  aria-describedby={"branch-select-title-#{branch.id}"}
                >
                  {gettext("Go")}
                  <.icon name="hero-arrow-right" class="size-4" />
                </.button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.empty_state
        :if={@entries == []}
        class="py-3"
        title={
          gettext(
            "You do not have access to any active branches. Please contact your system administrator."
          )
        }
      />

      <div
        :if={@kitchen_only? and not @available?}
        id="branch-select-no-kitchen"
        class="staff-card space-y-4 p-6"
      >
        <p class="staff-muted text-sm">
          {gettext(
            "None of your branches has a kitchen available in the app. Please contact your system administrator or log out."
          )}
        </p>
        <.button variant="outline" href={~p"/staff/auth/log_out"} method="delete">
          {gettext("Log out")}
        </.button>
      </div>
    </div>
    """
  end

  defp select_path(branch, _to, from) when is_binary(from),
    do: ~p"/staff/branches/select/#{branch.id}?#{%{from: from, selection: true}}"

  defp select_path(branch, nil, nil), do: ~p"/staff/branches/select/#{branch.id}"
  defp select_path(branch, to, nil), do: ~p"/staff/branches/select/#{branch.id}?#{%{to: to}}"

  defp chooser_navigation_branch(entries, from) do
    source_slug =
      case Regex.run(~r{^/staff/b/([^/]+)}, from || "") do
        [_, slug] -> slug
        _ -> nil
      end

    Enum.find_value(entries, fn %{branch: branch, kitchen?: available?} ->
      if available? and branch.slug == source_slug, do: branch
    end) ||
      Enum.find_value(entries, fn %{branch: branch, kitchen?: available?} ->
        if available?, do: branch
      end)
  end

  defp chooser_navigation_path(from, _to, %{slug: slug}) when is_binary(from) do
    if DelivestWeb.StaffNav.network_analytics_path?(URI.parse(from).path) do
      case StaffBranchPath.selection_destination(from, slug) do
        {:ok, branch_path} -> branch_path
        :error -> from
      end
    else
      from
    end
  end

  defp chooser_navigation_path(from, _to, _branch) when is_binary(from), do: from

  defp chooser_navigation_path(nil, to, %{slug: slug}) when is_binary(to) do
    source = "/staff/b/#{slug}#{to}"

    case StaffBranchPath.selection_intent(source, nil) do
      {:ok, %{source: canonical}} -> canonical
      :error -> nil
    end
  end

  defp chooser_navigation_path(_, _, _), do: nil
end
