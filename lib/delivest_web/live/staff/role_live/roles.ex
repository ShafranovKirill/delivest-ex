defmodule DelivestWeb.Staff.RoleLive.Roles do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Identity.{Role, RolePresets}

  import DelivestWeb.Staff.FoundationComponents, only: [confirm_dialog: 1]

  on_mount {DelivestWeb.Hooks.Permission, "roles.read"}

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    roles =
      staff
      |> Identity.list_all_roles()

    {:ok, assign(socket, roles: roles, role_to_delete: nil)}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :new, _params) do
    if Identity.can?(socket.assigns.current_staff, "roles.create") do
      assign(socket, page_title: gettext("Create role"), role: %Role{})
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to create role."))
      |> push_patch(to: ~p"/staff/roles")
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    if Identity.can?(socket.assigns.current_staff, "roles.update") do
      with {:ok, role} <- Identity.get_role(socket.assigns.current_staff, id),
           true <- Identity.manages_role?(socket.assigns.current_staff, role) do
        assign(socket, page_title: gettext("Edit role"), role: role)
      else
        _ ->
          socket
          |> put_flash(:error, gettext("You don't have permission to edit role."))
          |> push_patch(to: ~p"/staff/roles")
      end
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to edit role."))
      |> push_patch(to: ~p"/staff/roles")
    end
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: gettext("Roles"), role: nil)
  end

  @impl true
  def handle_info({DelivestWeb.Staff.RoleLive.RoleFormComponent, {:saved, role}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Role saved successfully"))
     |> update(:roles, fn roles ->
       if Enum.any?(roles, &(&1.id == role.id)) do
         Enum.map(roles, fn b -> if b.id == role.id, do: role, else: b end)
       else
         [role | roles]
       end
     end)
     |> push_patch(to: role_list_path(role.id))}
  end

  @impl true
  def handle_info(_msg, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("seed_roles", _, socket) do
    staff = socket.assigns.current_staff

    case RolePresets.seed(staff) do
      {:ok, results} ->
        count = Enum.count(results, &match?({:created, _}, &1))

        message =
          if count == 0,
            do: gettext("All base roles already exist"),
            else: gettext("Base roles created: %{count}", count: count)

        {:noreply,
         socket
         |> assign(roles: Identity.list_all_roles(staff))
         |> put_flash(:info, message)}

      {:error, :forbidden} ->
        {:noreply,
         put_flash(socket, :error, gettext("Only administrators can create base roles"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to create base roles"))}
    end
  end

  def handle_event("delete_click", %{"id" => id}, socket) do
    with true <- Identity.can?(socket.assigns.current_staff, "roles.delete"),
         {:ok, role} <- Identity.get_role(socket.assigns.current_staff, id),
         true <- Identity.manages_role?(socket.assigns.current_staff, role) do
      {:noreply, assign(socket, role_to_delete: role)}
    else
      _ ->
        {:noreply,
         put_flash(socket, :error, gettext("You don't have permission to delete role."))}
    end
  end

  def handle_event("confirm_delete", _, %{assigns: %{role_to_delete: %Role{} = role}} = socket) do
    case Identity.delete_role(socket.assigns.current_staff, role) do
      {:ok, deleted_role} ->
        roles = Enum.reject(socket.assigns.roles, &(&1.id == deleted_role.id))

        {:noreply,
         socket
         |> put_flash(:info, gettext("Role deleted successfully"))
         |> assign(roles: roles, role_to_delete: nil)}

      {:error, :role_in_use} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           gettext("Cannot delete role because it is assigned to staff members.")
         )
         |> assign(role_to_delete: nil)}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Failed to delete role"))
         |> assign(role_to_delete: nil)}
    end
  end

  def handle_event("confirm_delete", _, socket), do: {:noreply, socket}

  @impl true
  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, role_to_delete: nil)}
  end

  defp role_list_path(role_id) do
    path = ~p"/staff/roles"
    if role_id, do: path <> "#role-card-#{role_id}", else: path
  end

  def staff_page_header(assigns) do
    ~H"""
    <%= if @live_action == :index do %>
      <.page_toolbar id="roles-toolbar" title={gettext("Roles Management")}>
        <:more_actions :if={Identity.can?(@current_staff, "admin")}>
          <button
            id="seed-roles"
            type="button"
            phx-click="seed_roles"
            class="staff-button staff-button-ghost staff-button-sm justify-start"
          >{gettext("Create Base Roles")}</button>
        </:more_actions>
        <:primary_action>
          <.link
            :if={Identity.can?(@current_staff, "roles.create")}
            id="role-create"
            patch={~p"/staff/roles/new"}
            class="staff-button staff-button-primary staff-button-sm"
          >{gettext("Create Role")}</.link>
        </:primary_action>
      </.page_toolbar>
    <% else %>
      <.page_header title={@page_title}>
        <:actions>
          <.link
            :if={@live_action in [:new, :edit]}
            id="role-back-to-list"
            patch={role_list_path(@role.id)}
            class="staff-button staff-button-ghost"
          >{gettext("Back to roles")}</.link>
        </:actions>
      </.page_header>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div inert={@live_action in [:new, :edit]} class="space-y-6">
        <.empty_state :if={@roles == []} title={gettext("No roles")} />
        <.table id="roles" rows={@roles} row_id={fn role -> "role-card-#{role.id}" end}>
          <:col :let={role} label={gettext("Role")}>
            <.link
              :if={
                Identity.can?(@current_staff, "roles.update") and
                  Identity.manages_role?(@current_staff, role)
              }
              id={"role-edit-#{role.id}"}
              patch={~p"/staff/roles/#{role.id}/edit"}
              class="font-semibold hover:text-primary"
            >{role.name}</.link>
            <span
              :if={
                not (Identity.can?(@current_staff, "roles.update") and
                       Identity.manages_role?(@current_staff, role))
              }
              class="font-semibold"
            >{role.name}</span>
          </:col>
          <:action :let={role}>
            <.link
              :if={
                Identity.can?(@current_staff, "roles.update") and
                  Identity.manages_role?(@current_staff, role)
              }
              patch={~p"/staff/roles/#{role.id}/edit"}
              class="staff-button staff-button-ghost staff-button-sm staff-icon-button"
              title={gettext("Edit")}
              aria-label={gettext("Edit")}
            ><.icon name="hero-pencil-square" class="size-4" /></.link>
            <button
              :if={
                Identity.can?(@current_staff, "roles.delete") and
                  Identity.manages_role?(@current_staff, role)
              }
              type="button"
              phx-click="delete_click"
              phx-value-id={role.id}
              class="staff-button staff-button-ghost staff-button-sm staff-icon-button text-error"
              title={gettext("Delete")}
              aria-label={gettext("Delete")}
            ><.icon name="hero-trash" class="size-4" /></button>
          </:action>
        </.table>

        <.confirm_dialog
          :if={@role_to_delete}
          id="delete-modal"
          title={gettext("Delete Role")}
          message={
            gettext("Delete the role %{name}? This action cannot be undone.",
              name: @role_to_delete.name
            )
          }
          action={gettext("Delete")}
          stay_event="cancel_delete"
          action_event="confirm_delete"
        />
      </div>

      <.slide_over
        :if={@live_action in [:new, :edit] and @role}
        id="role-editor"
        title={@page_title}
        show
        wide
        return_focus_id={if(@role.id, do: "role-edit-#{@role.id}", else: "role-create")}
        on_close={JS.patch(role_list_path(@role.id))}
      >
        <div id="role-edit-page">
          <.live_component
            :if={@role}
            module={DelivestWeb.Staff.RoleLive.RoleFormComponent}
            id={@role.id || :new}
            action={@live_action}
            role={@role}
            current_staff={@current_staff}
            patch={role_list_path(@role.id)}
          />
        </div>
      </.slide_over>
    </div>
    """
  end
end
