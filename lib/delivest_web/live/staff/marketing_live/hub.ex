defmodule DelivestWeb.Staff.MarketingLive.Hub do
  use DelivestWeb, :live_view

  alias DelivestWeb.Staff.MarketingLive.Navigation
  alias DelivestWeb.Hooks.StaffActiveBranch

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Marketing"),
       current_branch: nil
     )
     |> Navigation.attach_refresh(:hub)
     |> attach_hook(:marketing_hub_areas, :handle_info, fn
       event, socket when event in [:role_updated, :staff_updated] ->
         recheck_access(socket)

       _, socket ->
         {:cont, socket}
     end)}
  end

  defp recheck_access(socket) do
    branch = socket.assigns.current_branch
    section = socket.assigns.section

    requested_slug =
      socket.assigns[:current_uri]
      |> then(&URI.parse(&1 || ""))
      |> Map.get(:query)
      |> then(&URI.decode_query(&1 || ""))
      |> Map.get("branch")

    requested_branch_available? =
      is_nil(requested_slug) or
        Enum.any?(socket.assigns.staff_branches, &(&1.slug == requested_slug))

    assigned? = is_nil(branch) or Enum.any?(socket.assigns.staff_branches, &(&1.id == branch.id))
    available? = Navigation.available_section?(socket.assigns, branch, section)
    hub_available? = Navigation.available_section?(socket.assigns, nil, :hub)

    cond do
      not hub_available? ->
        {:halt,
         socket |> assign(current_branch: nil, areas: []) |> redirect(to: ~p"/staff/dashboard")}

      not requested_branch_available? or not assigned? or not available? ->
        {:halt,
         socket |> assign(current_branch: nil, areas: []) |> redirect(to: ~p"/staff/marketing")}

      true ->
        {:cont, assign(socket, :areas, areas(socket.assigns))}
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    branch = StaffActiveBranch.for_params(socket.assigns, params)

    section =
      case params["section"] do
        "stocks" -> :stocks
        "promotions" -> :promotions
        "loyalty" -> :loyalty
        "links" -> :links
        _ -> :hub
      end

    socket =
      socket
      |> assign(current_branch: branch, section: section)
      |> Navigation.refresh_links(:hub)

    if Navigation.available_section?(socket.assigns, branch, section) do
      {:noreply, assign(socket, :areas, areas(socket.assigns))}
    else
      {:noreply, redirect(socket, to: ~p"/staff/dashboard")}
    end
  end

  @impl true
  def handle_info(event, socket) when event in [:role_updated, :staff_updated],
    do: {:noreply, socket}

  @impl true
  def handle_info(:features_changed, socket) do
    socket = Navigation.refresh_links(socket, :hub)

    if Navigation.available_section?(
         socket.assigns,
         socket.assigns.current_branch,
         socket.assigns.section
       ) do
      {:noreply, assign(socket, :areas, areas(socket.assigns))}
    else
      {:noreply, redirect(socket, to: ~p"/staff/dashboard")}
    end
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      navigation_label={gettext("Marketing areas")}
      subtitle={gettext("Choose a marketing area and branch.")}
    >
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="marketing-hub" class="space-y-6">
      <Navigation.navigation
        staff={@current_staff}
        branches={@staff_branches}
        links={@marketing_branch_links}
        branch={@current_branch}
        active={@section}
        part={:branches}
      />
      <.table
        id="marketing-areas"
        rows={@areas}
        empty_title={gettext("Choose a branch for branch marketing settings.")}
      >
        <:col :let={area} label={gettext("Marketing areas")}>
          <.link id={area.id} navigate={area.path} class="font-semibold">{area.name}</.link>
        </:col>
        <:col :let={area} label={gettext("Description")}>{area.description}</:col>
      </.table>
    </div>
    """
  end

  defp areas(assigns) do
    branch = assigns.current_branch

    policy =
      if assigns.marketing_policies_available? do
        path =
          if branch,
            do: Navigation.target(assigns.marketing_targets, branch, :policies),
            else: ~p"/staff/marketing/policies"

        [
          %{
            id: "marketing-policies-link",
            path: path,
            name: gettext("Marketing policies"),
            description: gettext("Rewards and customer segments across the franchise.")
          }
        ]
      else
        []
      end

    branch_areas =
      for {section, name, description} <- [
            {:stocks, gettext("Banners"), gettext("Photos shown as stories on the website.")},
            {:promotions, gettext("Discounts and promo codes"),
             gettext("Promotion rules and issued codes")},
            {:loyalty, gettext("Bonuses"), gettext("Branch bonus settings")},
            {:links, gettext("Advertising links"), gettext("Create and track campaign links")}
          ],
          Navigation.available_in_targets?(assigns.marketing_targets, branch, section) do
        path =
          if branch do
            Navigation.target(assigns.marketing_targets, branch, section)
          else
            ~p"/staff/marketing?#{%{section: section}}"
          end

        %{id: "marketing-area-#{section}", name: name, path: path, description: description}
      end

    policy ++ branch_areas
  end
end
