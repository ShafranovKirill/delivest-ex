defmodule DelivestWeb.Staff.MarketingLive.Navigation do
  use DelivestWeb, :html

  alias Delivest.{Features, Gateway, Identity}

  attr :staff, :any, required: true
  attr :branches, :list, required: true
  attr :links, :list, required: true
  attr :branch, :any, default: nil
  attr :active, :atom, required: true
  attr :part, :atom, default: :all, values: [:all, :areas, :branches]

  def navigation(assigns) do
    selected =
      Enum.find(assigns.links, fn {branch, _target} ->
        branch.id == (assigns.branch && assigns.branch.id)
      end)

    assigns =
      assigns
      |> assign(:selected, selected && elem(selected, 0))

    ~H"""
    <div id="marketing-branch-picker" class="space-y-3">
      <div
        :if={@links != []}
        id="marketing-branches"
        class="flex flex-wrap items-center gap-2 text-sm"
      >
        <span>{gettext("Branch")}</span>
        <.button
          :for={{branch, target} <- @links}
          navigate={target}
          variant={if(@selected && @selected.id == branch.id, do: "primary", else: "outline")}
          class="staff-button-xs"
        >{branch.name}</.button>
      </div>
      <p
        :if={is_nil(@selected)}
        id="marketing-choose-branch"
        class="text-sm text-base-content/60"
      >
        {gettext("Choose a branch for branch marketing settings.")}
      </p>
    </div>
    """
  end

  @doc "Prepares the marketing links once per URL, permission or feature change."
  def refresh_links(socket, active) do
    staff = socket.assigns.current_staff
    branches = Identity.prepare_branch_navigation(socket.assigns.staff_branches)
    ids = Enum.map(branches, & &1.id)

    gates =
      Features.enabled_branches_many(
        ~w(stocks promotions loyalty analytics_links),
        ids
      )

    policies? =
      Identity.can?(staff, "marketing.read") and
        Features.enabled?("marketing_policies", :franchise)

    targets =
      for branch <- branches,
          section <- [:stocks, :promotions, :loyalty, :links, :policies],
          target = enabled_target(staff, branch, section, gates, policies?),
          not is_nil(target),
          into: %{},
          do: {{section, branch.id}, target}

    active = if active == :hub, do: socket.assigns[:section] || :hub, else: active

    links =
      Enum.flat_map(branches, fn branch ->
        target =
          if active == :hub,
            do: hub_target(targets, branch),
            else: Map.get(targets, {active, branch.id})

        if target, do: [{branch, target}], else: []
      end)

    socket =
      socket
      |> Phoenix.Component.assign(:marketing_targets, targets)
      |> Phoenix.Component.assign(:marketing_branch_links, links)
      |> Phoenix.Component.assign(:marketing_policies_available?, policies?)

    if socket.view == DelivestWeb.Staff.MarketingLive.Bonuses,
      do: Phoenix.Component.assign(socket, :bonus_branches, Enum.map(links, &elem(&1, 0))),
      else: socket
  end

  def attach_refresh(socket, active) do
    Phoenix.LiveView.attach_hook(socket, :marketing_branch_links, :handle_info, fn
      event, socket when event in [:role_updated, :staff_updated] ->
        {:cont, refresh_links(socket, active)}

      _, socket ->
        {:cont, socket}
    end)
  end

  def target(targets, branch, section) when not is_nil(branch),
    do: Map.get(targets, {section, branch.id})

  def target(_targets, _branch, _section), do: nil

  def available_in_targets?(targets, nil, section),
    do: Enum.any?(targets, fn {{candidate, _id}, _path} -> candidate == section end)

  def available_in_targets?(targets, branch, section),
    do: not is_nil(target(targets, branch, section))

  def available_section?(assigns, _branch, :hub),
    do: assigns.marketing_policies_available? or map_size(assigns.marketing_targets) > 0

  def available_section?(assigns, branch, section),
    do: available_in_targets?(assigns.marketing_targets, branch, section)

  defp enabled_target(staff, branch, :stocks, gates, _policies?) do
    if Identity.authorize(staff, "stocks.read", branch.id) == :ok and
         MapSet.member?(gates["stocks"], branch.id),
       do: ~p"/staff/b/#{branch}/stocks"
  end

  defp enabled_target(staff, branch, :promotions, gates, _policies?) do
    if Identity.authorize(staff, "promotions.read", branch.id) == :ok and
         MapSet.member?(gates["promotions"], branch.id),
       do: ~p"/staff/b/#{branch}/promotions"
  end

  defp enabled_target(staff, branch, :loyalty, gates, _policies?) do
    if Identity.authorize(staff, "promotions.read", branch.id) == :ok and
         Gateway.own?(branch, :loyalty) and MapSet.member?(gates["loyalty"], branch.id),
       do: ~p"/staff/b/#{branch}/loyalty"
  end

  defp enabled_target(staff, branch, :links, gates, _policies?) do
    if Identity.authorize(staff, "statistics.read", branch.id) == :ok and
         MapSet.member?(gates["analytics_links"], branch.id),
       do: ~p"/staff/b/#{branch}/advertising-links"
  end

  defp enabled_target(_staff, branch, :policies, _gates, true),
    do: ~p"/staff/marketing/policies?#{%{branch: branch.slug}}"

  defp enabled_target(_staff, _branch, :policies, _gates, false), do: nil

  defp hub_target(targets, branch) do
    if Enum.any?(
         [:stocks, :promotions, :loyalty, :links, :policies],
         &Map.has_key?(targets, {&1, branch.id})
       ),
       do: ~p"/staff/marketing?#{%{branch: branch.slug}}"
  end
end
