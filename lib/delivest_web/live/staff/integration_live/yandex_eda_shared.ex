defmodule DelivestWeb.Staff.IntegrationLive.YandexEdaShared do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Integrations.YandexEda
  alias DelivestWeb.Staff.IntegrationLive.{HealthComponent, Presentation, YandexEdaAccess}

  on_mount {DelivestWeb.Hooks.Permission, "admin"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Yandex Eda"),
       rotation_dialog?: false,
       rotation_error: nil,
       selectable_branches: Identity.list_branch_for_staff(socket.assigns.current_staff)
     )
     |> assign_shared(YandexEda.get_settings())
     |> assign_context()}
  end

  @impl true
  def handle_event("save_shared", %{"yandex_eda_shared" => params}, socket) do
    params =
      case params do
        %{"push_client_secret" => ""} -> Map.delete(params, "push_client_secret")
        _ -> params
      end

    case YandexEda.update_settings(socket.assigns.current_staff, params) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign_shared(settings)
         |> assign_context()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "yandex-eda-shared"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, shared_form: to_form(changeset, as: "yandex_eda_shared"))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to save"))}
    end
  end

  def handle_event("open_rotation", _params, socket),
    do: {:noreply, assign(socket, rotation_dialog?: true, rotation_error: nil)}

  def handle_event("close_rotation", _params, socket),
    do: {:noreply, assign(socket, rotation_dialog?: false, rotation_error: nil)}

  def handle_event("rotate", _params, socket) do
    if socket.assigns.rotation_dialog? or
         not YandexEda.Settings.credentials?(socket.assigns.shared) do
      rotate_credentials(socket)
    else
      {:noreply, socket}
    end
  end

  defp rotate_credentials(socket) do
    case YandexEda.rotate_credentials(socket.assigns.current_staff) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign(rotation_dialog?: false, rotation_error: nil)
         |> assign_shared(settings)
         |> assign_context()
         |> put_flash(:info, gettext("New access for Yandex Eda is generated"))}

      {:error, :forbidden} ->
        {:noreply, rotation_error(socket, gettext("Permission denied"))}

      {:error, _reason} ->
        {:noreply, rotation_error(socket, gettext("Failed to save"))}
    end
  end

  defp rotation_error(%{assigns: %{rotation_dialog?: true}} = socket, message),
    do: assign(socket, rotation_error: message)

  defp rotation_error(socket, message), do: put_flash(socket, :error, message)

  defp assign_shared(socket, settings),
    do:
      assign(socket,
        shared: settings,
        shared_form: to_form(YandexEda.change_settings(settings), as: "yandex_eda_shared")
      )

  defp assign_context(socket), do: assign(socket, context: Presentation.context(nil))

  def staff_back_item(_assigns) do
    path = ~p"/staff/integrations"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={gettext("Access settings shared by every branch.")}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.live_component
        module={HealthComponent}
        id="yandex-eda-health"
        provider={:yandex_eda}
        branch_id={nil}
        staff={@current_staff}
        context={@context}
      />

      <YandexEdaAccess.access
        settings={@shared}
        form={@shared_form}
        dialog_open={@rotation_dialog?}
        error={@rotation_error}
      />

      <section class="space-y-2">
        <h2 class="font-bold">{gettext("Branch settings")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext("Choose a branch to manage its Yandex Eda settings.")}
        </p>
        <div class="flex flex-wrap gap-2">
          <.button
            :for={branch <- @selectable_branches}
            variant="outline"
            navigate={~p"/staff/b/#{branch}/integrations/yandex-eda"}
            class="staff-button-sm"
          >
            {branch.name}
          </.button>
        </div>
      </section>
    </div>
    """
  end
end
