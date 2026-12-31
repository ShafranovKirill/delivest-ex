defmodule DelivestWeb.Hooks.StaffActiveBranch do
  import Phoenix.LiveView
  import Phoenix.Component
  use Gettext, backend: DelivestWeb.Gettext
  alias Delivest.Identity
  alias Delivest.Features
  alias Delivest.Oms.Kitchen

  def working_branch(staff, branches \\ nil)
  def working_branch(nil, _branches), do: nil

  def working_branch(staff, branches) do
    branches = branches || Identity.list_branch_for_staff(staff, preload: :info)
    kitchen? = Kitchen.account?(staff)

    enabled_kitchens =
      if kitchen? do
        ids = Enum.map(branches, & &1.id)
        Features.enabled_branches_many(["kitchen"], ids) |> Map.get("kitchen", MapSet.new())
      else
        MapSet.new()
      end

    branches
    |> Enum.filter(fn branch ->
      Identity.has_branch_access?(staff, branch.id) and
        (not kitchen? or
           (Identity.can?(staff, "orders.cook") and
              Kitchen.working?(branch, MapSet.member?(enabled_kitchens, branch.id))))
    end)
    |> Enum.sort_by(fn branch -> {String.downcase(branch.name || ""), branch.id} end)
    |> then(fn authorized ->
      Enum.find(authorized, &(&1.id == staff.last_selected_branch_id)) || List.first(authorized)
    end)
  end

  def for_params(assigns, params) do
    branches =
      assigns[:navigation_allowed_branches] ||
        Identity.list_branch_for_staff(assigns[:current_staff], preload: :info)

    case params["branch"] || params["branch_slug"] do
      slug when is_binary(slug) and slug != "" ->
        Enum.find(branches, fn branch ->
          branch.slug == slug and Identity.has_branch_access?(assigns[:current_staff], branch.id)
        end)

      _ ->
        assigns[:working_branch] || working_branch(assigns[:current_staff], branches)
    end
  end

  def on_mount(:optional, _params, _session, socket) do
    staff = socket.assigns[:current_staff]
    branches = Identity.list_branch_for_staff(staff, preload: :info)
    socket = assign(socket, :navigation_allowed_branches, branches)

    case working_branch(staff, branches) do
      %{id: _} = branch ->
        socket = assign(socket, :working_branch, branch)

        if network_page?(socket) do
          {:cont, socket}
        else
          {:cont,
           socket |> assign(:active_branch_id, branch.id) |> assign(:current_branch, branch)}
        end

      nil ->
        {:cont, socket}
    end
  end

  def on_mount(:default, %{"branch_slug" => slug}, _session, socket) do
    staff = socket.assigns[:current_staff]
    branches = Identity.list_branch_for_staff(staff, preload: :info)

    with {:ok, branch} <- Identity.get_branch_by_slug(slug, preload: :info),
         true <- Identity.has_branch_access?(staff, branch.id) do
      {:cont,
       socket
       |> assign(:navigation_allowed_branches, branches)
       |> assign(:active_branch_id, branch.id)
       |> assign(:current_branch, branch)
       |> assign(:working_branch, branch)
       |> attach_hook(
         :staff_active_branch_reloaded,
         :handle_info,
         &check_branch_access_on_event/2
       )}
    else
      _ -> {:halt, to_select(socket, dgettext("errors", "Branch not found or access denied."))}
    end
  end

  def preferred_or_only(nil), do: :error

  def preferred_or_only(staff) do
    case working_branch(staff) do
      nil -> :error
      branch -> {:ok, branch}
    end
  end

  def accessible(staff, branch_id) when is_binary(branch_id) do
    with true <- Identity.has_branch_access?(staff, branch_id),
         {:ok, branch} <- Identity.get_branch(branch_id, preload: :info) do
      {:ok, branch}
    else
      _ -> :error
    end
  end

  def accessible(_staff, _branch_id), do: :error

  defp check_branch_access_on_event(event, socket)
       when event in [:staff_updated, :role_updated] do
    if Identity.has_branch_access?(socket.assigns.current_staff, socket.assigns.active_branch_id),
      do: {:cont, socket},
      else:
        {:halt, to_select(socket, dgettext("errors", "Access to this branch has been revoked."))}
  end

  defp check_branch_access_on_event(_message, socket), do: {:cont, socket}

  defp to_select(socket, message) do
    socket
    |> put_flash(:error, message)
    |> redirect(to: "/staff/branches/select")
  end

  defp network_page?(socket) do
    action = socket.assigns[:live_action]

    (is_atom(action) and String.starts_with?(Atom.to_string(action), "network_")) or
      socket.view == DelivestWeb.Staff.NetworkOperationsLive
  end
end
