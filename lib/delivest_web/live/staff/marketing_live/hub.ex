defmodule DelivestWeb.Staff.MarketingLive.Hub do
  use DelivestWeb, :live_view

  alias Delivest.{Features, Identity}
  alias DelivestWeb.Staff.MarketingLive.Navigation

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    if Navigation.available?(staff, socket.assigns.staff_branches) do
      {:ok,
       assign(socket,
         page_title: gettext("Marketing"),
         current_branch: nil
       )}
    else
      {:ok, redirect(socket, to: ~p"/staff/dashboard")}
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    branch = Enum.find(socket.assigns.staff_branches, &(&1.slug == params["branch"]))

    section =
      case params["section"] do
        "stocks" -> :stocks
        "promotions" -> :promotions
        "loyalty" -> :loyalty
        "links" -> :links
        _ -> :hub
      end

    if Navigation.available_section?(
         socket.assigns.current_staff,
         socket.assigns.staff_branches,
         branch,
         section
       ) do
      {:noreply, assign(socket, current_branch: branch, section: section)}
    else
      {:noreply, redirect(socket, to: ~p"/staff/dashboard")}
    end
  end

  @impl true
  def handle_info(:features_changed, socket) do
    if Navigation.available_section?(
         socket.assigns.current_staff,
         socket.assigns.staff_branches,
         socket.assigns.current_branch,
         socket.assigns.section
       ) do
      {:noreply, socket}
    else
      {:noreply, redirect(socket, to: ~p"/staff/dashboard")}
    end
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      navigation_label={gettext("Marketing areas")}
      title={gettext("Marketing")}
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
        branch={@current_branch}
        active={@section}
        part={:branches}
      />
      <.table
        id="marketing-areas"
        rows={areas(assigns)}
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
    staff = assigns.current_staff
    branch = assigns.current_branch

    policy =
      if Identity.can?(staff, "marketing.read") and
           Features.enabled?("marketing_policies", :franchise) do
        path =
          if branch,
            do: Navigation.branch_target(staff, branch, :policies),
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
          Navigation.available_section?(staff, assigns.staff_branches, branch, section) do
        path =
          if branch do
            Navigation.branch_target(staff, branch, section)
          else
            ~p"/staff/marketing?#{%{section: section}}"
          end

        %{id: "marketing-area-#{section}", name: name, path: path, description: description}
      end

    policy ++ branch_areas
  end
end
