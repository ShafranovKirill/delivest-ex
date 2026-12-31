defmodule DelivestWeb.Hooks.StaffAuth do
  import Phoenix.LiveView
  import Phoenix.Component
  alias Delivest.Identity

  def on_mount(:default, _params, session, socket) do
    locale = DelivestWeb.Plugs.Locale.restore_from_session(session)

    socket = assign(socket, :locale, locale)

    case session["staff_id"] do
      nil ->
        {:cont, assign(socket, :current_staff, nil)}

      staff_id ->
        case Identity.fresh_staff(staff_id) do
          %{id: _} = staff ->
            maybe_connect_auth_events(socket, staff)

            socket =
              socket
              |> assign(:current_staff, staff)
              |> attach_hook(:current_staff_reloaded, :handle_info, &reload_user_on_event/2)

            {:cont, socket}

          _ ->
            {:cont, assign(socket, :current_staff, nil)}
        end
    end
  end

  def on_mount(:require_authenticated_staff, _params, _session, socket) do
    if socket.assigns[:current_staff] do
      {:cont, socket}
    else
      {:halt, redirect(socket, to: "/staff/auth/login")}
    end
  end

  def maybe_connect_auth_events(socket, staff) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Delivest.PubSub, "staff_updates:#{staff.id}")
      Phoenix.PubSub.subscribe(Delivest.PubSub, "role_updates:#{staff.role_id}")
    end
  end

  defp reload_user_on_event(event, socket) when event in [:role_updated, :staff_updated] do
    case Identity.fresh_staff(socket.assigns.current_staff) do
      %{id: _} = fresh_staff ->
        if connected?(socket) and fresh_staff.role_id != socket.assigns.current_staff.role_id do
          Phoenix.PubSub.unsubscribe(
            Delivest.PubSub,
            "role_updates:#{socket.assigns.current_staff.role_id}"
          )

          Phoenix.PubSub.subscribe(Delivest.PubSub, "role_updates:#{fresh_staff.role_id}")
        end

        socket = assign(socket, :current_staff, fresh_staff)

        required_perm = socket.assigns[:required_permission]

        if not is_nil(required_perm) and not Identity.can?(fresh_staff, required_perm) do
          {:halt,
           socket
           |> put_flash(
             :error,
             Gettext.dgettext(
               DelivestWeb.Gettext,
               "errors",
               "You dont have permission to access this page"
             )
           )
           |> redirect(to: DelivestWeb.StaffBranchPath.home(socket.assigns[:current_branch]))}
        else
          {:cont, socket}
        end

      nil ->
        {:halt, push_event(socket, "force_staff_logout", %{})}
    end
  end

  defp reload_user_on_event(_message, socket), do: {:cont, socket}
end
