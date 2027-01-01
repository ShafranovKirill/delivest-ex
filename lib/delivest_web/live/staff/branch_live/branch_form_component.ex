defmodule DelivestWeb.Staff.BranchLive.BranchFormComponent do
  use DelivestWeb, :live_component

  import DelivestWeb.Staff.BranchLive.LocationFields

  import DelivestWeb.Staff.FoundationComponents,
    only: [changeset_errors: 1, error_summary: 1, form_section: 1, setting_row: 1]

  alias Delivest.Identity
  alias Delivest.Integrations.Dadata

  alias DelivestWeb.Staff.BranchLive.{
    BranchForm,
    Location,
    SettingsActions,
    SpecialHoursComponent,
    WorkingHoursComponent
  }

  @impl true
  def update(assigns, socket) do
    if same_context?(socket.assigns, assigns) do
      {:ok, assign(socket, Map.delete(assigns, :branch))}
    else
      socket = assign(socket, assigns)
      branch = Identity.prepare_branch_form(socket.assigns.branch)
      changeset = BranchForm.changeset(BranchForm.for_branch(branch), %{})

      {:ok,
       assign(socket,
         branch: branch,
         baseline: {branch, branch.info},
         conflict: false,
         draft_generation: Ecto.UUID.generate(),
         draft_context: draft_context(assigns),
         recovery_pending: true,
         form: to_form(changeset),
         preorder_draft: %{},
         address_map: Dadata.active?(),
         location_suggestions: []
       )}
    end
  end

  defp same_context?(previous, incoming) do
    previous[:form] && previous[:branch] &&
      previous.branch.id == incoming.branch.id &&
      previous.current_staff.id == incoming.current_staff.id &&
      previous[:action] == incoming.action &&
      Map.get(previous[:section] || %{}, :id) == Map.get(incoming.section, :id)
  end

  @impl true
  def handle_event("validate", %{"_target" => ["location_query"]} = params, socket) do
    {:noreply, assign(socket, location_suggestions: Location.suggest(params["location_query"]))}
  end

  def handle_event("validate", %{"branch_form" => params} = payload, socket) do
    case recover_draft(payload, socket) do
      nil ->
        {:noreply, socket}

      recovered_socket ->
        {params, recovered_socket} = form_params(params, payload, recovered_socket)

        changeset =
          recovered_socket.assigns.branch
          |> BranchForm.for_branch()
          |> BranchForm.changeset(params)
          |> Map.put(:action, :validate)

        {:noreply, assign(recovered_socket, form: to_form(changeset))}
    end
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

  def handle_event("save", %{"branch_form" => params} = payload, socket) do
    if current_draft?(payload, socket) do
      {params, socket} = form_params(params, payload, socket)

      socket.assigns.branch
      |> BranchForm.for_branch()
      |> BranchForm.changeset(params)
      |> save(socket)
    else
      {:noreply, socket}
    end
  end

  def handle_event("discard", _params, socket) do
    {:noreply, reset_form(socket, socket.assigns.branch)}
  end

  def handle_event("reload", _params, socket) do
    branch_id = socket.assigns.branch.id

    case Identity.reload_branch_for_staff(socket.assigns.current_staff, branch_id) do
      {:ok, branch} ->
        {:noreply,
         socket
         |> assign(
           branch: branch,
           baseline: {branch, branch.info},
           conflict: false
         )
         |> reset_form(branch)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Could not reload current settings"))}
    end
  end

  defp reset_form(socket, branch) do
    original = BranchForm.for_branch(branch)

    socket
    |> assign(
      form: to_form(BranchForm.changeset(original, %{})),
      draft_generation: Ecto.UUID.generate(),
      recovery_pending: false,
      preorder_draft: %{},
      location_suggestions: []
    )
    |> push_event("staff:settings-reset", %{id: "branch-form"})
    |> reset_map(original)
  end

  defp reset_map(%{assigns: %{address_map: true}} = socket, original) do
    push_event(socket, "location:center", %{lat: original.latitude, lng: original.longitude})
  end

  defp reset_map(socket, _original), do: socket

  defp put_location(socket, changes) do
    assign(socket, form: to_form(Ecto.Changeset.change(socket.assigns.form.source, changes)))
  end

  defp center_map(socket, %{latitude: lat, longitude: lng}) when is_float(lat) and is_float(lng),
    do: push_event(socket, "location:center", %{lat: lat, lng: lng})

  defp center_map(socket, _changes), do: socket

  defp form_params(
         %{"fulfillment" => values},
         payload,
         %{assigns: %{section: %{id: :preorders}}} = socket
       )
       when is_map(values) do
    fields = ~w(preorder_when_closed preorder_days)
    recovered = Map.get(payload, "preorder_draft", %{})
    recovered = if is_map(recovered), do: Map.take(recovered, fields), else: %{}

    draft =
      socket.assigns.preorder_draft
      |> Map.merge(recovered)
      |> Map.merge(Map.take(values, fields))
      |> Map.filter(fn {_name, value} ->
        is_binary(value) or is_boolean(value) or is_integer(value)
      end)

    saved = socket.assigns.form.source.data.fulfillment
    enabled = Map.get(values, "preorder_enabled", saved.preorder_enabled)
    selected = Map.take(values, ["preorder_enabled"])
    settings = if enabled in [false, "false"], do: selected, else: Map.merge(draft, selected)

    {%{"fulfillment" => settings}, assign(socket, :preorder_draft, draft)}
  end

  defp form_params(params, _payload, socket), do: {section_params(params, socket), socket}

  defp current_draft?(payload, socket),
    do:
      Map.get(payload, "draft_generation") == socket.assigns.draft_generation &&
        Map.get(payload, "draft_context") == socket.assigns.draft_context

  defp recover_draft(payload, socket) do
    generation = Map.get(payload, "draft_generation")

    cond do
      current_draft?(payload, socket) ->
        assign(socket, recovery_pending: false)

      socket.assigns.recovery_pending && is_binary(generation) && generation != "" &&
          Map.get(payload, "draft_context") == socket.assigns.draft_context ->
        assign(socket, draft_generation: generation, recovery_pending: false)

      true ->
        nil
    end
  end

  defp draft_context(assigns),
    do: "#{assigns.current_staff.id}:#{assigns.branch.id}:#{assigns.section.id}:#{assigns.action}"

  defp section_params(params, %{assigns: %{action: :new}}),
    do:
      Map.take(
        params,
        ~w(name slug code phone_number timezone address city latitude longitude is_active maintenance_enabled)
      )

  defp section_params(params, %{assigns: %{section: %{id: key}}})
       when key in [:fulfillment, :cancellation] do
    fields =
      case key do
        :cancellation -> ~w(client_cancellation)
        :fulfillment -> ~w(delivery pickup dine_in)
      end

    case params["fulfillment"] do
      values when is_map(values) -> %{"fulfillment" => Map.take(values, fields)}
      _ -> %{}
    end
  end

  defp section_params(_params, %{assigns: %{section: %{id: :preorders}}}), do: %{}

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
         |> assign(conflict: true)
         |> keep_draft(changeset)
         |> put_flash(
           :error,
           gettext("Settings changed elsewhere. Review the latest data before retrying.")
         )
         |> save_failed()}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> keep_draft(changeset)
         |> put_flash(:error, gettext("Permission denied"))
         |> save_failed()}
    end
  end

  defp keep_draft(socket, changeset),
    do: assign(socket, form: to_form(Map.put(changeset, :action, :insert)))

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

  defp settings_defaults(%{id: :preorders}, form) do
    saved = form.source.data.fulfillment

    Jason.encode!(%{
      "branch_form[fulfillment][preorder_days]" => to_string(saved.preorder_days),
      "branch_form[fulfillment][preorder_when_closed]" => to_string(saved.preorder_when_closed)
    })
  end

  defp settings_defaults(_section, _form), do: nil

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
        <.button
          variant="outline"
          type="button"
          phx-click="reload"
          phx-target={@myself}
          class="staff-button-sm"
        >{gettext("Reload settings")}</.button>
      </div>
      <.form
        for={@form}
        id="branch-form"
        phx-target={@myself}
        phx-change="validate"
        phx-auto-recover="validate"
        data-staff-dirty
        data-staff-settings={@action != :new && "branch_form"}
        data-staff-settings-defaults={settings_defaults(@section, @form)}
        phx-submit="save"
        class="space-y-6"
      >
        <input type="hidden" name="draft_generation" value={@draft_generation} />
        <input type="hidden" name="draft_context" value={@draft_context} />
        <.error_summary
          id="branch-form-errors"
          errors={changeset_errors(@form.source)}
          form_name="branch_form"
        />
        <.form_section
          id="branch-form-fields"
          title={gettext("Settings")}
          layout={
            if @section.id in [:preorders, :kitchen, :status, :rating, :cancellation],
              do: "settings",
              else: "default"
          }
        >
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
          <.setting_row
            :if={@section.id == :rating}
            id="branch-rating-row"
            variant="composite"
            control_id={@form[:manual_rating].id}
            label={gettext("Manual rating")}
          >
            <:control :let={described_by}>
              <div class="flex items-end gap-2">
                <.input
                  field={@form[:manual_rating]}
                  type="number"
                  min="1"
                  max="5"
                  step="0.1"
                  aria-describedby={described_by}
                />
                <.button
                  type="button"
                  variant="outline"
                  phx-click="clear_rating"
                  phx-target={@myself}
                  aria-label={gettext("Clear manual rating")}
                >
                  {gettext("Clear")}
                </.button>
              </div>
            </:control>
          </.setting_row>
          <div :if={@section.id == :status or @action == :new} class="foundation-settings-rows">
            <.setting_row
              id="branch-active-row"
              variant="switch"
              control_id={@form[:is_active].id}
              label={gettext("Active")}
            >
              <:control :let={described_by}>
                <.input
                  field={@form[:is_active]}
                  type="checkbox"
                  role="switch"
                  class="staff-switch"
                  aria-describedby={described_by}
                />
              </:control>
            </.setting_row>
            <.setting_row
              id="branch-maintenance-settings"
              variant="switch"
              control_id={@form[:maintenance_enabled].id}
              label={gettext("Maintenance for this branch")}
              description={gettext("Existing orders and staff tools remain available.")}
            >
              <:status :if={Delivest.Franchise.get_settings().maintenance_enabled}>
                <p id="branch-maintenance-inherited" class="text-sm text-warning">
                  {gettext(
                    "Maintenance is enabled for the entire franchise. This branch cannot override it."
                  )}
                </p>
              </:status>
              <:control :let={described_by}>
                <.input
                  field={@form[:maintenance_enabled]}
                  type="checkbox"
                  role="switch"
                  class="staff-switch"
                  aria-describedby={described_by}
                />
              </:control>
            </.setting_row>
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
            <div class="foundation-settings-rows" id="branch-preorders">
              <.setting_row
                id="branch-preorder-enabled-row"
                variant="switch"
                control_id={settings[:preorder_enabled].id}
                label={gettext("Allow preorders")}
                description={gettext("When disabled, customers can only order as soon as possible.")}
              >
                <:control :let={described_by}>
                  <.input
                    field={settings[:preorder_enabled]}
                    type="checkbox"
                    role="switch"
                    class="staff-switch"
                    aria-describedby={described_by}
                  />
                </:control>
              </.setting_row>
              <div
                :if={settings[:preorder_enabled].value in [true, "true"]}
                class="foundation-settings-rows"
              >
                <.setting_row
                  id="branch-preorder-closed-row"
                  variant="switch"
                  control_id={settings[:preorder_when_closed].id}
                  label={gettext("Allow preorders outside order intake hours")}
                >
                  <:control :let={described_by}>
                    <.input
                      field={settings[:preorder_when_closed]}
                      type="checkbox"
                      role="switch"
                      class="staff-switch"
                      aria-describedby={described_by}
                    />
                  </:control>
                </.setting_row>
                <.setting_row
                  id="branch-preorder-days-row"
                  control_id={settings[:preorder_days].id}
                  label={gettext("Maximum days in advance")}
                  description={
                    gettext(
                      "Enter 0 for today only, or 2 for today, tomorrow and the day after. Maximum 30 days."
                    )
                  }
                >
                  <:control :let={described_by}>
                    <.input
                      field={settings[:preorder_days]}
                      type="number"
                      min="0"
                      max="30"
                      required
                      unit={gettext("days")}
                      aria-describedby={described_by}
                    />
                  </:control>
                </.setting_row>
              </div>
              <%!-- Keep hidden draft values in the form for LiveView's reconnect recovery. --%>
              <input
                :for={{name, value} <- @preorder_draft}
                :if={settings[:preorder_enabled].value in [false, "false"]}
                type="hidden"
                name={"preorder_draft[#{name}]"}
                value={value}
              />
              <p class="text-sm text-base-content/70">
                {gettext("A manual pause blocks all new orders, including preorders.")}
              </p>
              <DelivestWeb.Staff.BranchLive.PreorderPreview.preview
                branch={@branch}
                form={@form}
                intake={@intake}
                refresh_at={@preorder_preview_at}
              />
            </div>
          </.inputs_for>

          <.inputs_for :let={method} :if={@section.id == :cancellation} field={@form[:fulfillment]}>
            <.setting_row
              id="branch-cancellation-row"
              variant="switch"
              control_id={method[:client_cancellation].id}
              label={gettext("Allow customers to cancel orders")}
              description={
                gettext(
                  "Customers can cancel only new orders that staff have not accepted yet. Other order restrictions still apply."
                )
              }
            >
              <:control :let={described_by}>
                <.input
                  field={method[:client_cancellation]}
                  type="checkbox"
                  role="switch"
                  class="staff-switch"
                  aria-describedby={described_by}
                />
              </:control>
            </.setting_row>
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
            <.setting_row
              id="branch-kitchen-enabled-row"
              variant="switch"
              control_id={kitchen[:enabled].id}
              label={gettext("Kitchen works")}
            >
              <:control :let={described_by}>
                <.input
                  field={kitchen[:enabled]}
                  type="checkbox"
                  role="switch"
                  class="staff-switch"
                  aria-describedby={described_by}
                />
              </:control>
            </.setting_row>
            <.setting_row
              id="branch-kitchen-lead-row"
              control_id={kitchen[:lead_minutes].id}
              label={gettext("Send to the kitchen, minutes before the time")}
            >
              <:control :let={described_by}>
                <.input
                  field={kitchen[:lead_minutes]}
                  type="number"
                  min="0"
                  unit={gettext("minutes")}
                  aria-describedby={described_by}
                />
              </:control>
            </.setting_row>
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

        <SettingsActions.bar
          :if={@action != :new}
          form_id="branch-form"
          save_id="branch-save"
          target={@myself}
        />
        <div :if={@action == :new} class="flex justify-end gap-3 border-t border-base-300 py-4">
          <.button variant="outline" navigate={~p"/staff/branches"}>
            {gettext("Cancel")}
          </.button>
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
