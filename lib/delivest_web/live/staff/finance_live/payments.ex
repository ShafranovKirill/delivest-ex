defmodule DelivestWeb.Staff.FinanceLive.Payments do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents,
    only: [error_summary: 1, changeset_errors: 1]

  alias Delivest.{Identity, Payments}
  alias Delivest.Identity.Branch.PaymentSettings
  alias Delivest.Integrations.Yookassa
  alias Delivest.Integrations.StaffAccess

  on_mount {DelivestWeb.Hooks.Permission, "finance.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch = socket.assigns.current_branch

    {:ok,
     socket
     |> assign(
       page_title: gettext("Payment methods"),
       can_edit:
         Identity.can?(Identity.fresh_staff(socket.assigns.current_staff), "finance.update"),
       online_ready: Yookassa.ready?()
     )
     |> assign_form(PaymentSettings.changeset(Payments.settings(branch), %{}))}
  end

  @impl true
  def handle_event("validate", %{"payments" => params}, socket) do
    changeset =
      socket.assigns.current_branch
      |> Payments.settings()
      |> PaymentSettings.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"payments" => params}, socket) do
    case Identity.update_payments(
           Identity.fresh_staff(socket.assigns.current_staff),
           socket.assigns.current_branch,
           params
         ) do
      {:ok, branch} ->
        {:noreply,
         socket
         |> assign(current_branch: branch)
         |> assign_form(PaymentSettings.changeset(Payments.settings(branch), %{}))
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "payments-form"})}

      {:error, :info, %Ecto.Changeset{}} ->
        {:noreply,
         socket
         |> assign_form(
           PaymentSettings.changeset(Payments.settings(socket.assigns.current_branch), params)
           |> Map.put(:action, :validate)
         )
         |> put_flash(:error, gettext("Failed to save"))
         |> push_event("staff:form-failed", %{id: "payments-form"})}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign_form(
           PaymentSettings.changeset(Payments.settings(socket.assigns.current_branch), params)
           |> Map.put(:action, :validate)
         )
         |> put_flash(:error, gettext("Permission denied"))
         |> push_event("staff:form-failed", %{id: "payments-form"})}
    end
  end

  defp assign_form(socket, changeset),
    do: assign(socket, form: to_form(changeset, as: "payments"))

  defp integration_path(branch) do
    if StaffAccess.allowed?(:yookassa),
      do: ~p"/staff/integrations/yookassa?#{%{return_branch: branch.slug}}",
      else: ~p"/staff/settings/features?#{%{feature: "integration_yookassa"}}"
  end

  def staff_back_item(assigns) do
    path = ~p"/staff/branches/#{assigns.current_branch.slug}/edit"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar
      compact={assigns[:compact_settings_header] || false}
      id="payment-methods-toolbar"
    >
      <:primary_action :if={@can_edit}>
        <.button
          variant="primary"
          type="submit"
          form="payments-form"
          data-staff-save="edit"
          class="staff-button-sm"
          phx-disable-with={gettext("Saving...")}
        >{gettext("Save")}</.button>
      </:primary_action>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.form
        for={@form}
        id="payments-form"
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <.error_summary
          id="payments-form-errors"
          errors={changeset_errors(@form.source)}
          form_name="payments"
        />
        <div id="payment-methods-section" class="space-y-4">
          <.input
            field={@form[:cash]}
            type="checkbox"
            label={gettext("Cash to the courier")}
            disabled={not @can_edit}
          />
          <.input
            field={@form[:card_offline]}
            type="checkbox"
            label={gettext("Card to the courier")}
            disabled={not @can_edit}
          />
          <.input
            field={@form[:online]}
            type="checkbox"
            label={gettext("Online payment (YooKassa)")}
            disabled={not @can_edit or not @online_ready}
          />
          <div
            :if={not @online_ready}
            id="online-unavailable"
            data-slot="alert"
            role="status"
            class="staff-card flex items-start gap-3 p-4 text-sm"
          >
            <.icon name="hero-information-circle" class="size-5 shrink-0" />
            <div class="space-y-2">
              <p>
                {gettext("Connect YooKassa and pass the connection check in the integrations first.")}
              </p>
              <.link
                :if={Identity.can?(@current_staff, "admin")}
                navigate={integration_path(@current_branch)}
                class="staff-link inline-block"
              >
                {gettext("Open YooKassa settings")}
              </.link>
            </div>
          </div>
          <div :if={@form[:online].value in [true, "true"]} class="pl-7 space-y-1">
            <.input
              field={@form[:skip_confirmation_call]}
              type="checkbox"
              label={gettext("Do not call the customer to confirm paid orders")}
              disabled={not @can_edit}
            />
            <p class="text-sm text-base-content/60">
              {gettext(
                "A paid order is accepted automatically and the customer sees \"Order accepted, we started cooking\". If the operator changes the order, they call the customer."
              )}
            </p>
          </div>
          <p :if={@form[:cash].errors != []} class="text-sm text-error">
            {gettext("Enable at least one payment method")}
          </p>
        </div>
      </.form>
    </div>
    """
  end
end
