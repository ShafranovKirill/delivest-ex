defmodule DelivestWeb.Staff.CategoryLive.CategoryFormComponent do
  use DelivestWeb, :live_component

  alias Delivest.{Identity, Net}
  alias Delivest.Net.Category

  import DelivestWeb.Staff.FoundationComponents,
    only: [form_section: 1, error_summary: 1, changeset_errors: 1]

  use Gettext, backend: DelivestWeb.Gettext

  @spec update(map(), Phoenix.LiveView.Socket.t()) :: {:ok, Phoenix.LiveView.Socket.t()}
  @impl true
  def update(%{category: category} = assigns, socket) do
    changeset = Category.changeset(category, %{})

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:form, to_form(changeset))}
  end

  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  @impl true
  def handle_event("validate", %{"category" => category_params}, socket) do
    changeset =
      socket.assigns.category
      |> Category.changeset(category_params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset))}
  end

  def handle_event("save", %{"category" => category_params}, socket) do
    save_category(socket, socket.assigns.action, category_params)
  end

  defp save_category(socket, :edit, category_params) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    category = socket.assigns.category

    case Net.update_category(staff, category, category_params) do
      {:ok, updated_category} ->
        notify_parent({:saved, updated_category})

        {:noreply,
         socket
         |> put_flash(:info, gettext("Category updated successfully"))
         |> push_event("staff:form-saved", %{id: "category-form"})
         |> push_patch(to: socket.assigns.patch)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      {:error, :conflict} ->
        changeset = Category.changeset(category, category_params) |> Map.put(:action, :update)

        {:noreply,
         socket
         |> assign(form: to_form(changeset))
         |> put_flash(:error, gettext("Settings changed. Review and confirm again."))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("You don't have permission to perform this action."))
         |> assign(
           form:
             to_form(Category.changeset(category, category_params) |> Map.put(:action, :update))
         )}
    end
  end

  defp save_category(socket, :new, category_params) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)
    branch_id = socket.assigns.branch_id

    case Net.create_category(staff, branch_id, category_params) do
      {:ok, created_category} ->
        notify_parent({:saved, created_category})

        {:noreply,
         socket
         |> put_flash(:info, gettext("Category created successfully"))
         |> push_event("staff:form-saved", %{id: "category-form"})
         |> push_patch(to: socket.assigns.patch)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("You don't have permission to perform this action."))
         |> assign(
           form:
             to_form(
               Category.changeset(%Category{}, category_params)
               |> Map.put(:action, :insert)
             )
         )}
    end
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col">
      <.form
        for={@form}
        id="category-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty
        phx-submit="save"
        class="flex flex-col h-full"
      >
        <div class="flex-1 overflow-y-auto p-6 space-y-6">
          <.error_summary
            id="category-error-summary"
            errors={changeset_errors(@form.source)}
            form_name={@form.name}
          />
          <.form_section id="category-main-section" title={gettext("Category")}>
            <.input
              field={@form[:name]}
              type="text"
              label={gettext("Category Name")}
              required
              autofocus
            />
            <.input field={@form[:is_active]} type="checkbox" label={gettext("Active")} />
          </.form_section>
        </div>

        <DelivestWeb.Staff.FoundationComponents.editor_actions
          id="category-form-actions"
          patch={@patch}
        />
      </.form>
    </div>
    """
  end
end
