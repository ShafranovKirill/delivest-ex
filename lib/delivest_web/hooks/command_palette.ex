defmodule DelivestWeb.Hooks.CommandPalette do
  import Phoenix.Component
  import Phoenix.LiveView

  alias DelivestWeb.{CommandSearch, StaffHeader}

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> assign(
       command_query: "",
       command_groups: [],
       command_branch_id: nil,
       command_initialized?: false
     )
     |> attach_hook(:command_palette, :handle_event, &handle_event/3)
     |> attach_hook(:command_palette_refresh, :handle_info, fn
       :features_changed, socket -> {:cont, search(socket, socket.assigns[:command_query] || "")}
       _, socket -> {:cont, socket}
     end)}
  end

  defp handle_event("command_search", %{"query" => query}, socket),
    do: {:halt, search(socket, query)}

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  def refresh(socket), do: search(socket, socket.assigns[:command_query] || "")

  def refresh_if_branch_changed(socket) do
    branch = navigation_branch(socket.assigns)
    branch_id = branch && branch.id

    if socket.assigns[:command_initialized?] and socket.assigns[:command_branch_id] == branch_id do
      socket
    else
      search(socket, socket.assigns[:command_query] || "")
    end
  end

  defp search(socket, query) do
    %{current_staff: staff} = socket.assigns

    navigation_branch = navigation_branch(socket.assigns)
    actual_branch = StaffHeader.scope_branch_from_assigns(socket.assigns) || navigation_branch

    assign(socket,
      command_query: query,
      command_branch_id: navigation_branch && navigation_branch.id,
      command_initialized?: true,
      command_groups:
        CommandSearch.run(staff, actual_branch, query, navigation_branch: navigation_branch)
    )
  end

  defp navigation_branch(assigns) do
    (assigns[:prepared_staff_navigation] && assigns.prepared_staff_navigation.branch) ||
      assigns[:working_branch] || StaffHeader.navigation_branch_from_assigns(assigns)
  end
end
