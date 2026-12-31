defmodule DelivestWeb.Hooks.StaffBranches do
  import Phoenix.Component

  alias Delivest.Identity
  alias DelivestWeb.Hooks.StaffActiveBranch

  def on_mount(:default, _params, _session, socket) do
    branches =
      socket.assigns[:navigation_allowed_branches] ||
        Identity.list_branch_for_staff(socket.assigns.current_staff, preload: :info)

    {:cont,
     assign(socket,
       staff_branches: branches,
       staff_franchise_name: Delivest.Franchise.get_settings().name,
       navigation_allowed_branches: branches,
       working_branch:
         socket.assigns[:working_branch] ||
           StaffActiveBranch.working_branch(socket.assigns.current_staff, branches)
     )}
  end
end
