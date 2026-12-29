defmodule DelivestWeb.Staff.RoleLive.RoleFormComponent do
  use DelivestWeb, :live_component

  alias Delivest.Identity
  alias Delivest.Identity.{Role, Definitions}
  alias Delivest.Features
  alias Delivest.Features.Registry

  import DelivestWeb.Staff.FoundationComponents,
    only: [form_section: 1, error_summary: 1, changeset_errors: 1, editor_actions: 1]

  use Gettext, backend: DelivestWeb.Gettext

  @spec update(map(), Phoenix.LiveView.Socket.t()) :: {:ok, Phoenix.LiveView.Socket.t()}
  @impl true
  def update(%{role: role} = assigns, socket) do
    previous_role_id = socket.assigns[:role] && socket.assigns.role.id
    previous_action = socket.assigns[:action]
    changeset = Role.changeset(role, %{})

    disabled_features =
      Registry.permission_features()
      |> Enum.reject(&Features.enabled?(&1, :franchise))

    grouped_permissions =
      Definitions.permissions()
      |> Enum.filter(&Delivest.Identity.grants_permissions?(assigns.current_staff, [&1]))
      |> Enum.reject(&(Registry.permission_feature(&1) in disabled_features))
      |> Enum.group_by(fn perm ->
        parts = String.split(perm, ".")
        if length(parts) == 1, do: "system", else: hd(parts)
      end)

    socket =
      socket
      |> assign(assigns)
      |> assign(:grouped_permissions, grouped_permissions)
      |> assign_new(:save_error, fn -> nil end)

    if is_nil(socket.assigns[:form]) || previous_role_id != role.id ||
         previous_action != assigns.action do
      {:ok, assign(socket, :form, to_form(changeset))}
    else
      {:ok, socket}
    end
  end

  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  @impl true
  def handle_event("validate", %{"role" => role_params}, socket) do
    role_params = normalize_params(role_params)

    changeset =
      socket.assigns.role
      |> Role.changeset(role_params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset), save_error: nil)}
  end

  def handle_event("save", %{"role" => role_params}, socket) do
    role_params = normalize_params(role_params)
    save_role(socket, socket.assigns.action, role_params)
  end

  defp save_role(socket, :edit, role_params) do
    actor = Identity.fresh_staff(socket.assigns.current_staff)

    result =
      if actor,
        do: Identity.update_role(actor, socket.assigns.role, role_params),
        else: {:error, :forbidden}

    case result do
      {:ok, role} ->
        notify_parent({:saved, role})

        {:noreply,
         socket
         |> put_flash(:info, gettext("Role updated successfully"))
         |> push_event("staff:form-saved", %{id: "role-form"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(
           form:
             to_form(
               Role.changeset(socket.assigns.role, role_params)
               |> Map.put(:action, :update)
             )
         )
         |> assign(save_error: gettext("You don't have permission to save this role."))
         |> put_flash(:error, gettext("You don't have permission to save this role."))}
    end
  end

  defp save_role(socket, :new, role_params) do
    actor = Identity.fresh_staff(socket.assigns.current_staff)
    result = if actor, do: Identity.create_role(actor, role_params), else: {:error, :forbidden}

    case result do
      {:ok, role} ->
        notify_parent({:saved, role})

        {:noreply,
         socket
         |> put_flash(:info, gettext("Role created successfully"))
         |> push_event("staff:form-saved", %{id: "role-form"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(
           form: to_form(Role.changeset(%Role{}, role_params) |> Map.put(:action, :insert))
         )
         |> assign(save_error: gettext("You don't have permission to save this role."))
         |> put_flash(:error, gettext("You don't have permission to save this role."))}
    end
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})

  defp normalize_params(params) do
    permissions =
      params
      |> Map.get("permissions", [])
      |> case do
        map when is_map(map) -> Map.values(map)
        list when is_list(list) -> list
        _ -> []
      end
      |> List.wrap()
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    Map.put(params, "permissions", permissions)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col">
      <p
        :if={@save_error}
        id="role-save-error"
        role="alert"
        class="staff-alert staff-alert-error mb-4"
      >
        {@save_error}
      </p>
      <.form
        for={@form}
        id="role-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty
        phx-submit="save"
        class="flex flex-col h-full"
      >
        <div class="flex-1 space-y-6 pb-5">
          <.error_summary
            id="role-error-summary"
            errors={changeset_errors(@form.source)}
            form_name={@form.name}
          />
          <.form_section id="role-main-section" title={gettext("Role")}>
            <.input
              field={@form[:name]}
              type="text"
              label={gettext("Role Name")}
              required
              autofocus
            />
          </.form_section>

          <.form_section id="role-permissions-section" title={gettext("Permissions")}>
            <div class="space-y-6">
              <input type="hidden" name="role[permissions][]" value="" />

              <section
                :for={{group, perms} <- Enum.sort(@grouped_permissions)}
                aria-labelledby={"permission-group-#{group}-heading"}
                class="space-y-2"
              >
                <% selected = Enum.count(perms, &(&1 in List.wrap(@form[:permissions].value))) %>
                <% group_label = Gettext.dgettext(DelivestWeb.Gettext, "permissions", group) %>
                <div class="flex items-center justify-between gap-3">
                  <h3 id={"permission-group-#{group}-heading"} class="text-sm font-medium">
                    {group_label}
                  </h3>
                  <.button
                    variant="outline"
                    id={"permission-group-#{group}"}
                    type="button"
                    role="checkbox"
                    aria-checked={permission_group_state(selected, length(perms))}
                    aria-label={group_label}
                    aria-controls={"permissions-#{group}-table"}
                    phx-hook=".PermissionGroup"
                    class="staff-button-sm"
                  >
                    {selected} / {length(perms)}
                  </.button>
                </div>
                <.table
                  id={"permissions-#{group}"}
                  rows={perms}
                  show_column_chooser={false}
                >
                  <:col :let={perm} label={gettext("Permissions")}>
                    <.input
                      type="checkbox"
                      id={"checkbox-#{perm}"}
                      name="role[permissions][]"
                      checked_value={perm}
                      unchecked_value={nil}
                      checked={perm in List.wrap(@form[:permissions].value)}
                      label={perm_label(perm)}
                      class="staff-checkbox staff-checkbox-sm"
                    />
                  </:col>
                </.table>
              </section>
              <script :type={Phoenix.LiveView.ColocatedHook} name=".PermissionGroup">
                export default {
                  mounted() {
                    this.toggleGroup = () => {
                      const table = document.getElementById(this.el.getAttribute("aria-controls"));
                      const permissions = [...table.querySelectorAll('input[type="checkbox"]')];
                      const checked = permissions.some((permission) => !permission.checked);
                      for (const permission of permissions) permission.checked = checked;
                      permissions[0]?.dispatchEvent(new Event("change", { bubbles: true }));
                    };
                    this.el.addEventListener("click", this.toggleGroup);
                  },
                  destroyed() {
                    this.el.removeEventListener("click", this.toggleGroup);
                  },
                };
              </script>
            </div>
          </.form_section>
        </div>

        <.editor_actions
          id="role-form-actions"
          patch={@patch}
          save_action={if @action == :new, do: "create", else: "edit"}
        />
      </.form>
    </div>
    """
  end

  defp permission_group_state(0, _count), do: "false"
  defp permission_group_state(count, count), do: "true"
  defp permission_group_state(_selected, _count), do: "mixed"

  defp perm_label(perm) do
    if perm == "franchise.read" do
      Gettext.dgettext(DelivestWeb.Gettext, "permissions", perm)
    else
      action = perm |> String.split(".") |> List.last()
      Gettext.dgettext(DelivestWeb.Gettext, "permissions", action)
    end
  end
end
