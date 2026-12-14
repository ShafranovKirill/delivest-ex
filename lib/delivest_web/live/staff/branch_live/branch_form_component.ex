defmodule DelivestWeb.Staff.BranchLive.BranchFormComponent do
  use DelivestWeb, :live_component

  import DelivestWeb.Staff.BranchLive.LocationFields

  import DelivestWeb.Staff.FoundationComponents,
    only: [changeset_errors: 1, error_summary: 1, form_section: 1]

  alias Delivest.Identity
  alias Delivest.Identity.Branch
  alias Delivest.Integrations.Dadata

  alias DelivestWeb.Staff.BranchLive.{
    BranchForm,
    Location,
    SpecialHoursComponent,
    WorkingHoursComponent
  }

  @impl true
  def update(assigns, socket) do
    same_context? =
      socket.assigns[:form] && socket.assigns[:branch] &&
        socket.assigns.branch.id == assigns.branch.id &&
        socket.assigns[:action] == assigns.action &&
        Map.get(socket.assigns[:section] || %{}, :id) == Map.get(assigns.section, :id)

    if same_context? do
      {:ok, assign(socket, Map.delete(assigns, :branch))}
    else
      socket = assign(socket, assigns)
      branch = Delivest.Repo.preload(socket.assigns.branch, :info)
      changeset = BranchForm.changeset(BranchForm.for_branch(branch), %{})

      {:ok,
       assign(socket,
         branch: branch,
         baseline: {branch, branch.info},
         conflict: false,
         form: to_form(changeset),
         address_map: Dadata.active?(),
         location_suggestions: []
       )}
    end
  end

  @impl true
  def handle_event("validate", %{"_target" => ["location_query"]} = params, socket) do
    {:noreply, assign(socket, location_suggestions: Location.suggest(params["location_query"]))}
  end

  def handle_event("validate", %{"branch_form" => params}, socket) do
    changeset =
      socket.assigns.branch
      |> BranchForm.for_branch()
      |> BranchForm.changeset(section_params(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset))}
  end

  def handle_event("pick_location", %{"index" => index}, socket) do
    case Enum.at(socket.assigns.location_suggestions, String.to_integer(index)) do
      nil ->
        {:noreply, socket}

      address ->
        changes = Location.changes(address)

        {:noreply,
         socket
         |> put_location(changes)
         |> assign(location_suggestions: [])
         |> center_map(changes)}
    end
  end

  def handle_event("location_moved", %{"lat" => lat, "lng" => lng}, socket) do
    {:noreply, put_location(socket, Location.at(lat / 1, lng / 1))}
  end

  def handle_event("clear_rating", _params, socket) do
    changeset = Ecto.Changeset.put_change(socket.assigns.form.source, :manual_rating, nil)
    {:noreply, assign(socket, form: to_form(changeset))}
  end

  def handle_event("save", %{"branch_form" => params}, socket) do
    socket.assigns.branch
    |> BranchForm.for_branch()
    |> BranchForm.changeset(section_params(params, socket))
    |> save(socket)
  end

  def handle_event("reload", _params, socket) do
    branch_id = socket.assigns.branch.id

    with :ok <-
           Identity.authorize(
             Identity.fresh_staff(socket.assigns.current_staff),
             "branches.read",
             branch_id
           ),
         %Branch{} = branch <- Delivest.Repo.get(Branch, branch_id) do
      branch = Delivest.Repo.preload(branch, :info)

      {:noreply,
       socket
       |> assign(
         branch: branch,
         baseline: {branch, branch.info},
         conflict: false,
         form: to_form(BranchForm.changeset(BranchForm.for_branch(branch), %{}))
       )
       |> push_event("staff:form-saved", %{id: "branch-form"})}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Could not reload current settings"))}
    end
  end

  defp put_location(socket, changes) do
    assign(socket, form: to_form(Ecto.Changeset.change(socket.assigns.form.source, changes)))
  end

  defp center_map(socket, %{latitude: lat, longitude: lng}) when is_float(lat) and is_float(lng),
    do: push_event(socket, "location:center", %{lat: lat, lng: lng})

  defp center_map(socket, _changes), do: socket

  defp section_params(params, %{assigns: %{action: :new}}),
    do:
      Map.take(
        params,
        ~w(name slug code phone_number timezone address city latitude longitude is_active maintenance_enabled)
      )

  defp section_params(params, %{assigns: %{section: %{id: key}}})
       when key in [:fulfillment, :cancellation, :preorders] do
    fields =
      case key do
        :cancellation -> ~w(client_cancellation)
        :preorders -> ~w(preorder_enabled preorder_when_closed preorder_days)
        :fulfillment -> ~w(delivery pickup dine_in)
      end

    case params["fulfillment"] do
      values when is_map(values) -> %{"fulfillment" => Map.take(values, fields)}
      _ -> %{}
    end
  end

  defp section_params(params, %{assigns: %{section: %{id: :hours}}} = socket) do
    current = Ecto.Changeset.get_field(socket.assigns.form.source, :working_hours) || %{}
    %{"working_hours" => Map.merge(current, params["working_hours"] || %{})}
  end

  defp section_params(params, %{assigns: %{section: %{id: key}}}) do
    fields = %{
      general: ~w(name slug code phone_number timezone),
      status: ~w(is_active maintenance_enabled),
      rating: ~w(manual_rating),
      location: ~w(address city latitude longitude),
      kitchen: ~w(kitchen),
      links: ~w(vk_url whatsapp_url instagram_url)
    }

    Map.take(params, Map.fetch!(fields, key))
  end

  defp save(%Ecto.Changeset{valid?: false} = changeset, socket),
    do:
      {:noreply,
       socket
       |> assign(form: to_form(Map.put(changeset, :action, :insert)))
       |> save_failed()}

  defp save(changeset, socket) do
    {branch_params, info_params} = BranchForm.to_params(changeset)

    case persist(socket.assigns, branch_params, info_params) do
      {:ok, branch} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Branch saved successfully"))
         |> push_navigate(to: sections_path(branch))}

      {:error, _step, %Ecto.Changeset{} = error} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Please check the highlighted fields"))
         |> assign(form: to_form(copy_errors(changeset, error)))
         |> save_failed()}

      {:error, :kitchen_replan, _reason} ->
        {:noreply, socket |> put_flash(:error, gettext("Failed to save")) |> save_failed()}

      {:error, :conflict} ->
        {:noreply,
         socket
         |> assign(conflict: true, form: to_form(Map.put(changeset, :action, :insert)))
         |> put_flash(
           :error,
           gettext("Settings changed elsewhere. Review the latest data before retrying.")
         )
         |> save_failed()}

      {:error, :forbidden} ->
        {:noreply, socket |> put_flash(:error, gettext("Permission denied")) |> save_failed()}
    end
  end

  defp persist(%{action: :new, current_staff: staff}, branch_params, info_params),
    do: Identity.create_branch(Identity.fresh_staff(staff), branch_params, info_params)

  defp persist(
         %{current_staff: staff, branch: branch, baseline: baseline},
         branch_params,
         info_params
       ),
       do:
         Identity.update_branch(Identity.fresh_staff(staff), branch, branch_params, info_params,
           expected: baseline
         )

  defp copy_errors(changeset, error) do
    changeset =
      Enum.reduce(error.errors, changeset, fn {field, {message, opts}}, acc ->
        Ecto.Changeset.add_error(acc, field, message, opts)
      end)

    changeset =
      Enum.reduce([:fulfillment, :kitchen], changeset, fn field, acc ->
        case Ecto.Changeset.get_change(error, field) do
          %Ecto.Changeset{valid?: false} = nested ->
            %{acc | changes: Map.put(acc.changes, field, nested), valid?: false}

          _ ->
            acc
        end
      end)

    Map.put(changeset, :action, :insert)
  end

  defp save_failed(socket), do: push_event(socket, "staff:form-failed", %{id: "branch-form"})

  defp sections_path(branch), do: ~p"/staff/branches/#{branch.slug}/edit"

  defp cancel_path(%{action: :new}), do: ~p"/staff/branches"
  defp cancel_path(%{branch: branch}), do: sections_path(branch)

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <div
        :if={@conflict}
        id="branch-form-conflict"
        role="alert"
        class="staff-alert staff-alert-warning mb-4"
      >
        <span>{gettext(
          "Settings changed elsewhere. Your draft is still here; reload current settings to start again."
        )}</span>
        <button
          type="button"
          phx-click="reload"
          phx-target={@myself}
          class="staff-button staff-button-sm staff-button-ghost"
        >{gettext("Reload settings")}</button>
      </div>
      <.form
        for={@form}
        id="branch-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty
        phx-submit="save"
        class="space-y-6"
      >
        <.error_summary
          id="branch-form-errors"
          errors={changeset_errors(@form.source)}
          form_name="branch_form"
        />
        <.form_section id="branch-form-fields" title={gettext("Settings")}>
          <div :if={@section.id == :general} class="space-y-4">
            <div class="grid gap-4 sm:grid-cols-2">
              <.input field={@form[:name]} type="text" label={gettext("Branch Name")} required />
              <.input field={@form[:slug]} type="text" label={gettext("Branch Slug")} required />
              <.input
                field={@form[:code]}
                type="text"
                label={gettext("Branch code")}
                placeholder={gettext("MSK1")}
                maxlength="6"
                class="staff-input w-full uppercase"
              />
              <.input field={@form[:phone_number]} type="tel" label={gettext("Phone Number")} />
              <.input
                field={@form[:timezone]}
                type="select"
                label={gettext("Time zone")}
                options={DelivestWeb.Staff.TimezoneOptions.branch_options()}
              />
            </div>
          </div>
          <div :if={@section.id == :rating} class="flex items-end gap-2">
            <.input
              field={@form[:manual_rating]}
              type="number"
              min="1"
              max="5"
              step="0.1"
              label={gettext("Manual rating")}
            />
            <button
              type="button"
              class="staff-button staff-button-ghost"
              phx-click="clear_rating"
              phx-target={@myself}
            >
              {gettext("Clear")}
            </button>
          </div>
          <div :if={@section.id == :status or @action == :new} class="space-y-4">
            <.input
              field={@form[:is_active]}
              type="checkbox"
              role="switch"
              class="staff-switch"
              label={gettext("Active")}
            />
            <div id="branch-maintenance-settings" class="border-t border-base-300 pt-4 space-y-2">
              <.input
                field={@form[:maintenance_enabled]}
                type="checkbox"
                role="switch"
                class="staff-switch"
                label={gettext("Maintenance for this branch")}
              />
              <p
                :if={Delivest.Franchise.get_settings().maintenance_enabled}
                id="branch-maintenance-inherited"
                class="text-sm text-warning"
              >
                {gettext(
                  "Maintenance is enabled for the entire franchise. This branch cannot override it."
                )}
              </p>
              <p class="text-sm text-base-content/60">
                {gettext("Existing orders and staff tools remain available.")}
              </p>
            </div>
          </div>

          <.inputs_for :let={method} :if={@section.id == :fulfillment} field={@form[:fulfillment]}>
            <div class="space-y-4">
              <.table
                id="branch-fulfillment-methods"
                show_column_chooser={false}
                rows={[
                  %{field: method[:delivery], label: gettext("Delivery")},
                  %{field: method[:pickup], label: gettext("Pickup")},
                  %{field: method[:dine_in], label: gettext("Dine in")}
                ]}
              >
                <:col :let={row} label={gettext("Fulfillment")}>{row.label}</:col>
                <:col :let={row} label={gettext("Active")}>
                  <.input
                    field={row.field}
                    type="checkbox"
                    role="switch"
                    class="staff-switch"
                    aria-label={row.label}
                  />
                </:col>
              </.table>
              <p class="text-sm text-base-content/60">
                {gettext(
                  "When all methods are off, customers cannot place orders. Existing orders are kept."
                )}
              </p>
            </div>
          </.inputs_for>

          <.inputs_for :let={settings} :if={@section.id == :preorders} field={@form[:fulfillment]}>
            <div class="space-y-4" id="branch-preorders">
              <.input
                field={settings[:preorder_enabled]}
                type="checkbox"
                role="switch"
                label={gettext("Allow preorders")}
              />
              <p class="text-sm text-base-content/70">
                {gettext("When disabled, customers can only order as soon as possible.")}
              </p>
              <div :if={settings[:preorder_enabled].value in [true, "true"]} class="space-y-4">
                <.input
                  field={settings[:preorder_when_closed]}
                  type="checkbox"
                  role="switch"
                  label={gettext("Allow preorders outside order intake hours")}
                />
                <.input
                  field={settings[:preorder_days]}
                  type="number"
                  min="0"
                  max="30"
                  required
                  label={gettext("Maximum days in advance")}
                />
                <p class="text-sm text-base-content/70">
                  {gettext(
                    "Enter 0 for today only, or 2 for today, tomorrow and the day after. Maximum 30 days."
                  )}
                </p>
              </div>
              <p class="text-sm text-base-content/70">
                {gettext("A manual pause blocks all new orders, including preorders.")}
              </p>
            </div>
          </.inputs_for>

          <.inputs_for :let={method} :if={@section.id == :cancellation} field={@form[:fulfillment]}>
            <div class="space-y-2">
              <.input
                field={method[:client_cancellation]}
                type="checkbox"
                label={gettext("Allow customers to cancel orders")}
              />
              <p class="mt-1 text-sm text-base-content/60">
                {gettext(
                  "Customers can cancel only new orders that staff have not accepted yet. Other order restrictions still apply."
                )}
              </p>
            </div>
          </.inputs_for>

          <.location_fields
            :if={@section.id == :location or @action == :new}
            form={@form}
            map={@address_map}
            suggestions={@location_suggestions}
            target={@myself}
          />

          <.live_component
            :if={@section.id == :hours}
            module={WorkingHoursComponent}
            id="working-hours-editor"
            working_hours={Ecto.Changeset.get_field(@form.source, :working_hours) || %{}}
          />
          <p
            :for={error <- @form[:working_hours].errors}
            :if={@section.id == :hours}
            class="text-sm text-error"
          >
            {translate_error(error)}
          </p>

          <.inputs_for :let={kitchen} :if={@section.id == :kitchen} field={@form[:kitchen]}>
            <.link
              :if={Identity.can?(@current_staff, "admin")}
              id="branch-kitchen-availability"
              navigate={~p"/staff/settings/features?#{%{branch: @branch.slug, feature: "kitchen"}}"}
              class="staff-link"
            >{gettext("Kitchen screen availability")}</.link>
            <.input
              field={kitchen[:enabled]}
              type="checkbox"
              role="switch"
              class="staff-switch"
              label={gettext("Kitchen works")}
            />
            <div class="grid gap-4 sm:grid-cols-2">
              <.input
                field={kitchen[:lead_minutes]}
                type="number"
                min="0"
                label={gettext("Send to the kitchen, minutes before the time")}
              />
            </div>
          </.inputs_for>

          <.table
            :if={@section.id == :links}
            id="branch-links"
            show_column_chooser={false}
            rows={[
              %{field: @form[:vk_url], channel: "VK", label: gettext("VK Link")},
              %{field: @form[:whatsapp_url], channel: "WhatsApp", label: gettext("WhatsApp Link")},
              %{field: @form[:instagram_url], channel: "Instagram", label: gettext("Instagram Link")}
            ]}
          >
            <:col :let={row} label={gettext("Channel")}>{row.channel}</:col>
            <:col :let={row} label={gettext("Link")}>
              <.input field={row.field} type="text" aria-label={row.label} />
            </:col>
          </.table>
        </.form_section>

        <div class="flex justify-end gap-3 border-t border-base-300 py-4">
          <.link navigate={cancel_path(assigns)} class="staff-button staff-button-ghost">{gettext(
            "Cancel"
          )}</.link>
        </div>
      </.form>

      <.live_component
        :if={@section.id == :hours and @action != :new}
        module={SpecialHoursComponent}
        id="special-hours-editor"
        branch={@branch}
        staff={@current_staff}
      />
    </div>
    """
  end
end
