defmodule DelivestWeb.Hooks.StaffBranches do
  import Phoenix.Component

  alias Delivest.Identity

  def on_mount(:default, _params, _session, socket) do
    branches = Identity.list_branch_for_staff(socket.assigns.current_staff, preload: :info)

    {:cont,
     assign(socket,
       staff_branches: branches,
       staff_franchise_name: Delivest.Franchise.get_settings().name,
       navigation_allowed_branches: branches
     )}
  end
end
