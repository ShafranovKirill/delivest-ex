defmodule DelivestWeb.Staff.ClientLive.ClientFormComponent do
  use DelivestWeb, :live_component

  alias Delivest.Identity
  alias Delivest.Identity.Client

  @impl true
  def update(assigns, socket) do
    previous_client = socket.assigns[:client]
    previous_action = socket.assigns[:action]
    socket = assign(socket, assigns)

    if is_nil(socket.assigns[:form]) or previous_client.id != assigns.client.id or
         previous_action != assigns.action do
      status_options =
        Enum.map(Client.statuses(), fn status ->
          {humanize_status(status), Atom.to_string(status)}
        end)

      socket =
        socket
        |> assign(:form, to_form(Client.changeset(assigns.client, %{})))
        |> assign(:status_options, status_options)

      {:ok, socket}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_event("validate", %{"client" => params}, socket) do
    changeset =
      socket.assigns.client
      |> Client.changeset(client_params(params, socket.assigns.current_staff))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset))}
  end

  @impl true
  def handle_event("save", %{"client" => params}, socket) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    socket = assign(socket, current_staff: staff)
    save_client_with_params(socket, socket.assigns.action, client_params(params, staff))
  end

  defp client_params(params, staff) do
    fields = ~w(phone name operator_note)
    fields = if Identity.can?(staff, "clients.update"), do: ["status" | fields], else: fields
    Map.take(params, fields)
  end

  defp save_client_with_params(socket, :edit, params) do
    case Identity.update_client(
           socket.assigns.current_staff,
           socket.assigns.client,
           params
         ) do
      {:ok, client} ->
        notify_parent({:saved, client})
        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> preserve_form(params)
         |> put_flash(:error, gettext("You don't have permission to update clients."))}
    end
  end

  defp save_client_with_params(socket, :new, params) do
    with true <- Identity.can?(socket.assigns.current_staff, "clients.create"),
         {:ok, client} <- Identity.create_client(params, socket.assigns.current_staff) do
      notify_parent({:saved, client})
      {:noreply, socket}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      denied when denied in [false, {:error, :forbidden}] ->
        {:noreply,
         socket
         |> preserve_form(params)
         |> put_flash(:error, gettext("You don't have permission to create clients."))}
    end
  end

  defp preserve_form(socket, params) do
    changeset =
      socket.assigns.client
      |> Client.changeset(params)
      |> Map.put(:action, :validate)

    assign(socket, form: to_form(changeset))
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})

  defp humanize_status(:guest), do: gettext("Guest")
  defp humanize_status(:active), do: gettext("Active")
  defp humanize_status(:blocked), do: gettext("Blocked")
  defp humanize_status(status), do: Atom.to_string(status)

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col">
      <.form
        for={@form}
        id="client-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty
        phx-submit="save"
        class="flex flex-col h-full"
      >
        <div class="flex-1 overflow-y-auto p-6 space-y-6">
          <DelivestWeb.Staff.FoundationComponents.form_section
            id="client-details-section"
            title={gettext("Client Details")}
          >
            <.input
              field={@form[:phone]}
              type="tel"
              label={gettext("Phone Number")}
              placeholder="+79991112233"
              autocomplete="tel"
              required
            />

            <.input
              field={@form[:name]}
              type="text"
              label={gettext("Name")}
              placeholder={gettext("Client Name")}
              autocomplete="name"
            />

            <.input field={@form[:operator_note]} type="textarea" label={gettext("Operator note")} />
            <.input
              :if={Identity.can?(@current_staff, "clients.update")}
              field={@form[:status]}
              type="select"
              label={gettext("Status")}
              options={@status_options}
              required
            />
          </DelivestWeb.Staff.FoundationComponents.form_section>
        </div>

        <DelivestWeb.Staff.FoundationComponents.editor_actions
          id="client-form-actions"
          patch={@patch}
        />
      </.form>
    </div>
    """
  end
end
