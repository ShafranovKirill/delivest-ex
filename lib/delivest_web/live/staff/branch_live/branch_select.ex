defmodule DelivestWeb.Staff.BranchLive.BranchSelect do
  use DelivestWeb, :live_view

  alias Delivest.{Couriers, Features, Identity}
  alias Delivest.Analytics.Reports
  alias Delivest.Oms.Kitchen

  alias DelivestWeb.{KitchenAccess, StaffBranchPath}

  @impl true
  def mount(params, _session, socket) do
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

    {:ok,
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
       network_path: if(entries == [], do: nil, else: network_choice_path(staff, from, to))
     )}
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      title={gettext("Select a branch")}
      back={@return_to}
    />
    """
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
      network_path={@network_path}
    />
    """
  end

  attr :entries, :list, required: true
  attr :kitchen_only?, :boolean, required: true
  attr :available?, :boolean, required: true
  attr :to, :string, default: nil
  attr :from, :string, default: nil
  attr :network_path, :string, default: nil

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

      <div :if={@network_path} id="branch-select-all" class="flex justify-end">
        <.link
          id="branch-select-all-go"
          href={@network_path}
          class="staff-button staff-button-primary"
        >
          <.icon name="hero-building-office-2" class="size-4" />
          {gettext("All branches")}
        </.link>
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
                <.link
                  :if={available?}
                  id={"branch-select-go-#{branch.id}"}
                  href={select_path(branch, @to, @from)}
                  aria-describedby={"branch-select-title-#{branch.id}"}
                  class="staff-button"
                >
                  {gettext("Go")}
                  <.icon name="hero-arrow-right" class="size-4" />
                </.link>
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
        <.link href={~p"/staff/auth/log_out"} method="delete" class="staff-button">
          {gettext("Log out")}
        </.link>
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

  defp network_choice_path(staff, source, to) do
    cond do
      Kitchen.account?(staff) or Couriers.account?(staff) or is_binary(to) ->
        nil

      is_nil(source) ->
        ~p"/staff/branches/all"

      true ->
        case StaffBranchPath.transition(source, :network) do
          {:ok, %{path: destination}} ->
            if network_allowed?(staff, destination),
              do: ~p"/staff/branches/all?#{%{from: source}}"

          _ ->
            nil
        end
    end
  end

  defp network_allowed?(staff, destination) do
    path = URI.parse(destination).path

    if path == "/staff/statistics" or String.starts_with?(path, "/staff/analytics/") do
      Identity.can?(staff, "statistics.read") and Identity.can?(staff, "statistics.network")
    else
      true
    end
  end
end
