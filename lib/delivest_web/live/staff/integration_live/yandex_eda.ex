defmodule DelivestWeb.Staff.IntegrationLive.YandexEda do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Integrations.YandexEda
  alias Delivest.Integrations.YandexEda.BranchSettings
  alias Delivest.LocalTime

  alias DelivestWeb.Staff.IntegrationLive.{
    HealthComponent,
    JournalComponent,
    Presentation,
    YandexEdaMenu,
    YandexEdaBusy,
    YandexEdaPause,
    YandexEdaReconciliation
  }

  on_mount {DelivestWeb.Hooks.Permission, "integrations.read"}

  @impl true
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    {:ok,
     socket
     |> assign(
       page_title: gettext("Yandex Eda"),
       can_edit_shared: Identity.can?(staff, "admin"),
       can_edit_branch: Identity.can?(staff, "integrations.update"),
       can_edit_products: Identity.can?(staff, "products.update"),
       push_available: YandexEda.push_available?(),
       can_reconcile: Identity.can?(staff, "orders.read"),
       can_pause: Identity.can?(staff, "stops.update"),
       pause_dialog?: false,
       pause_error: nil,
       reconcile_date: LocalTime.today(LocalTime.timezone(socket.assigns.current_branch.id)),
       reconciliation: nil,
       busy_mode: YandexEda.busy_mode(socket.assigns.current_branch.id)
     )
     |> assign_branch(YandexEda.get_branch_settings(socket.assigns.current_branch.id))
     |> assign_context()
     |> load_menu()
     |> load_pauses()}
  end

  @impl true
  def handle_event("validate", %{"yandex_eda" => params}, socket) do
    changeset =
      socket.assigns.branch_settings
      |> YandexEda.change_branch_settings(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "yandex_eda"))}
  end

  def handle_event("save", %{"yandex_eda" => params}, socket) do
    socket.assigns.current_staff
    |> YandexEda.update_branch_settings(socket.assigns.current_branch.id, params)
    |> case do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign_branch(settings)
         |> assign_context()
         |> load_menu()
         |> load_pauses()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "yandex-eda-branch"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "yandex_eda"))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("open_pause", _params, socket) do
    %{can_pause: allowed?, branch_settings: settings, push_available: push?} = socket.assigns

    {:noreply,
     assign(socket, pause_dialog?: allowed? and settings.enabled and push?, pause_error: nil)}
  end

  def handle_event("close_pause", _params, socket),
    do: {:noreply, assign(socket, pause_dialog?: false, pause_error: nil)}

  def handle_event(
        "pause",
        %{"minutes" => minutes, "tag" => tag},
        %{assigns: %{pause_dialog?: true}} = socket
      ) do
    case YandexEda.pause(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id,
           parse_minutes(minutes),
           tag
         ) do
      {:ok, _body} ->
        socket = assign(socket, pause_dialog?: false, pause_error: nil)
        pause_result({:ok, nil}, socket, gettext("The branch is paused in Yandex Eda"))

      {:error, :forbidden} ->
        {:noreply, assign(socket, pause_error: error_message(:forbidden))}

      {:error, _reason} ->
        {:noreply, assign(socket, pause_error: gettext("Yandex Eda did not accept the request"))}
    end
  end

  def handle_event("pause", _params, socket), do: {:noreply, socket}

  def handle_event("resume", %{"id" => id}, socket) do
    socket.assigns.current_staff
    |> YandexEda.resume(socket.assigns.current_branch.id, [id])
    |> pause_result(socket, gettext("The pause is lifted"))
  end

  def handle_event("reconcile", %{"date" => value}, socket) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        staff = socket.assigns.current_staff
        branch_id = socket.assigns.current_branch.id

        {:noreply,
         socket
         |> assign(reconcile_date: date)
         |> assign_async(:reconciliation, fn ->
           with {:ok, result} <- YandexEda.reconcile(staff, branch_id, date),
                do: {:ok, %{reconciliation: result}}
         end)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Pick a day"))}
    end
  end

  def handle_event("product", %{"product_id" => product_id} = params, socket) do
    attrs = Map.take(params, ["enabled", "price"])

    case YandexEda.update_product(socket.assigns.current_staff, product_id, attrs) do
      {:ok, _channel_product} ->
        {:noreply, load_menu(socket)}

      {:error, reason} ->
        {:noreply, socket |> load_menu() |> put_flash(:error, error_message(reason))}
    end
  end

  defp assign_context(socket) do
    assign(socket, context: Presentation.context(socket.assigns.current_branch.id))
  end

  defp assign_branch(socket, settings),
    do:
      assign(socket,
        branch_settings: settings,
        form: to_form(YandexEda.change_branch_settings(settings), as: "yandex_eda")
      )

  defp load_menu(socket) do
    case YandexEda.menu(socket.assigns.current_branch.id) do
      {:ok, menu} -> assign(socket, menu: menu)
      {:error, _reason} -> assign(socket, menu: [])
    end
  end

  defp load_pauses(
         %{assigns: %{push_available: true, can_pause: true, branch_settings: %{enabled: true}}} =
           socket
       ) do
    branch_id = socket.assigns.current_branch.id

    assign_async(socket, :pauses, fn ->
      with {:ok, list} <- YandexEda.pauses(branch_id), do: {:ok, %{pauses: list}}
    end)
  end

  defp load_pauses(socket), do: assign(socket, pauses: Phoenix.LiveView.AsyncResult.ok([]))

  defp pause_result({:ok, _body}, socket, message),
    do: {:noreply, socket |> load_pauses() |> put_flash(:info, message)}

  defp pause_result({:error, :forbidden}, socket, _message),
    do: {:noreply, put_flash(socket, :error, error_message(:forbidden))}

  defp pause_result({:error, _reason}, socket, _message),
    do: {:noreply, put_flash(socket, :error, gettext("Yandex Eda did not accept the request"))}

  defp parse_minutes(minutes) do
    case Integer.parse(minutes) do
      {value, ""} when value > 0 -> value
      _other -> nil
    end
  end

  defp error_message(:forbidden), do: gettext("Permission denied")
  defp error_message(_reason), do: gettext("Failed to save")

  defp accept_mode_options,
    do: [{gettext("Automatically"), "auto"}, {gettext("Manually by staff"), "manual"}]

  defp round_options, do: [{"1 ₽", 1}, {"5 ₽", 5}, {"10 ₽", 10}]

  defp vat_options do
    for rate <- BranchSettings.vat_rates(),
        do: {if(rate == 0, do: gettext("No VAT"), else: "#{rate}%"), rate}
  end

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/integrations"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={
        gettext(
          "Orders from Yandex Eda and Delivery Club come to the app. Yandex reads the menu, the stop list and order statuses from us."
        )
      }
    >
      <:actions :if={@can_edit_branch}>
        <.button
          variant="primary"
          type="submit"
          form="yandex-eda-branch"
          phx-disable-with={gettext("Saving...")}
        >{gettext("Save")}</.button>
      </:actions>
    </.page_header>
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
        branch_id={@current_branch.id}
        staff={@current_staff}
        context={@context}
      />

      <.button
        :if={@can_edit_shared}
        variant="outline"
        navigate={~p"/staff/integrations/yandex-eda"}
        class="staff-button-sm"
      >
        {gettext("Shared Yandex Eda access settings")}
      </.button>

      <.form
        for={@form}
        id="yandex-eda-branch"
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <div>
          <h2 class="font-bold">{gettext("Branch")} «{@current_branch.name}»</h2>
          <p class="text-sm text-base-content/60">
            {gettext("The branch is a separate restaurant in Yandex Eda, its id is %{id}.",
              id: @current_branch.id
            )}
          </p>
        </div>

        <.input
          field={@form[:enabled]}
          type="checkbox"
          role="switch"
          class="staff-switch"
          label={gettext("Take orders from Yandex Eda")}
          disabled={not @can_edit_branch}
        />

        <div class="grid gap-4 sm:grid-cols-2">
          <.input
            field={@form[:accept_mode]}
            type="select"
            label={gettext("Order confirmation")}
            options={accept_mode_options()}
            disabled={not @can_edit_branch}
          />
          <.input
            :if={@form[:accept_mode].value in [:manual, "manual"]}
            field={@form[:accept_minutes]}
            type="number"
            label={gettext("Minutes to confirm")}
            disabled={not @can_edit_branch}
          />
        </div>

        <div class="grid gap-4 sm:grid-cols-2">
          <.input
            field={@form[:markup_percent]}
            type="number"
            label={gettext("Price markup, %")}
            disabled={not @can_edit_branch}
          />
          <.input
            field={@form[:round_to]}
            type="select"
            label={gettext("Round marked up prices up to")}
            options={round_options()}
            disabled={not @can_edit_branch}
          />
          <.input
            field={@form[:vat]}
            type="select"
            label={gettext("VAT in the menu")}
            options={vat_options()}
            disabled={not @can_edit_branch}
          />
        </div>
      </.form>

      <YandexEdaBusy.plate
        :if={@branch_settings.enabled}
        busy={@busy_mode}
        branch_id={@current_branch.id}
      />

      <YandexEdaPause.pause
        :if={@push_available and @branch_settings.enabled}
        pauses={@pauses}
        can_edit={@can_pause}
        dialog_open={@pause_dialog?}
        error={@pause_error}
      />

      <YandexEdaReconciliation.reconciliation
        :if={@push_available and @can_reconcile}
        branch={@current_branch}
        date={@reconcile_date}
        result={@reconciliation}
      />

      <YandexEdaMenu.menu
        menu={@menu}
        enabled={@branch_settings.enabled}
        can_edit={@can_edit_products}
      />

      <.live_component
        module={JournalComponent}
        id="yandex-eda-journal"
        provider={:yandex_eda}
        branch_id={nil}
      />
    </div>
    """
  end
end
