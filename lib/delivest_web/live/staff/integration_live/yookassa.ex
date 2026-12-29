defmodule DelivestWeb.Staff.IntegrationLive.Yookassa do
  use DelivestWeb, :live_view
  import DelivestWeb.Staff.FoundationComponents, only: [form_section: 1, setting_row: 1]

  alias Delivest.Integrations.Yookassa
  alias Delivest.Identity
  alias DelivestWeb.Staff.IntegrationLive.{HealthComponent, JournalComponent, Presentation}

  on_mount {DelivestWeb.Hooks.Permission, "admin"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Online payment"),
       shop: nil,
       selectable_branches: Identity.list_branch_for_staff(socket.assigns.current_staff)
     )
     |> assign_settings(Yookassa.get_settings())
     |> assign_context()}
  end

  @impl true
  def handle_event("validate", %{"yookassa" => params}, socket) do
    changeset =
      socket.assigns.settings
      |> Yookassa.change_settings(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "yookassa"))}
  end

  def handle_event("save", %{"yookassa" => params}, socket) do
    case Yookassa.update_settings(socket.assigns.current_staff, params) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign_settings(settings)
         |> assign_context()
         |> assign(shop: nil)
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "yookassa-settings"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "yookassa"))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("check", _params, socket) do
    shop =
      case Yookassa.shop(socket.assigns.settings) do
        {:ok, shop} -> shop
        {:error, _reason} -> :error
      end

    {:noreply, assign(socket, shop: shop)}
  end

  defp assign_settings(socket, settings) do
    assign(socket,
      settings: settings,
      form: to_form(Yookassa.change_settings(settings), as: "yookassa")
    )
  end

  defp assign_context(socket) do
    assign(socket, context: Presentation.context(nil))
  end

  @impl true
  def handle_params(params, _url, socket) do
    branch = Enum.find(socket.assigns.selectable_branches, &(&1.slug == params["return_branch"]))
    {:noreply, assign(socket, :return_path, branch && ~p"/staff/b/#{branch}/finance/payments")}
  end

  def staff_back_item(assigns) do
    path =
      assigns.return_path ||
        if(
          assigns[:current_branch] &&
            String.starts_with?(assigns[:current_path] || "", "/staff/b/"),
          do: ~p"/staff/b/#{assigns.current_branch}/integrations",
          else: ~p"/staff/integrations"
        )

    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={
        gettext("Card and SBP payments through YooKassa. The shop is shared by every branch.")
      }
    >
      <:actions>
        <.button
          variant="primary"
          type="submit"
          form="yookassa-settings"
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
        id="yookassa-health"
        provider={:yookassa}
        branch_id={nil}
        staff={@current_staff}
        context={@context}
      />

      <div id="yookassa-payment-link" data-slot="alert" class="staff-alert">
        <.icon name="hero-information-circle" class="size-5" />
        <span>
          {gettext(
            "The shop keys are shared by every branch. Enable online payment separately in each branch's Finance → Payment settings."
          )}
          <span :for={branch <- @selectable_branches} class="block">
            <.link
              navigate={~p"/staff/b/#{branch}/finance/payments"}
              class="staff-link staff-link-primary"
            >
              {gettext("Finance → Payment · %{name}", name: branch.name)}
            </.link>
          </span>
        </span>
      </div>

      <.form
        for={@form}
        id="yookassa-settings"
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <.form_section id="yookassa-connection" title={gettext("Connection")} layout="settings">
          <.setting_row id="yookassa-shop-id" label={gettext("Shop ID")} control_id="yookassa_shop_id">
            <:control :let={described_by}>
              <.input field={@form[:shop_id]} type="text" aria-describedby={described_by} />
            </:control>
          </.setting_row>
          <.setting_row
            id="yookassa-secret-key"
            label={gettext("Secret key")}
            description={if @settings.secret_key, do: gettext("Leave empty to keep the saved key.")}
            control_id="yookassa_secret_key"
          >
            <:control :let={described_by}>
              <.input
                field={@form[:secret_key]}
                type="password"
                value={nil}
                autocomplete="new-password"
                placeholder={@settings.secret_key && "••••••••"}
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>

          <.setting_row
            id="yookassa-saved-payments"
            label="Сохранённые способы оплаты"
            description="После подключения сохранения способов в ЮKassa"
            control_id="yookassa_saved_payment_methods_enabled"
            variant="switch"
          >
            <:control :let={described_by}>
              <.input
                field={@form[:saved_payment_methods_enabled]}
                type="checkbox"
                role="switch"
                class="staff-switch"
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>
        </.form_section>

        <div class="flex justify-end gap-2">
          <.button
            :if={@settings.id}
            variant="outline"
            type="button"
            id="yookassa-check"
            phx-click="check"
            phx-disable-with={gettext("Checking...")}
          >
            {gettext("Shop details")}
          </.button>
        </div>
      </.form>

      <section
        :if={@shop}
        id="yookassa-shop"
        class="space-y-2 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <p :if={@shop == :error} id="yookassa-shop-error" class="text-error">
          {gettext("YooKassa did not accept the shop ID and the key.")}
        </p>

        <div :if={is_map(@shop)} class="space-y-2">
          <p>
            {gettext("Shop %{id}", id: @shop.account_id)}
            <span :if={@shop.test} class="staff-badge staff-badge-warning staff-badge-sm">{gettext(
              "test"
            )}</span>
            <span :if={!@shop.enabled} class="staff-badge staff-badge-error staff-badge-sm">
              {gettext("not connected")}
            </span>
          </p>
          <p
            :if={@shop.receipts_conflict}
            id="yookassa-receipts-conflict"
            class="rounded-box bg-warning/15 px-3 py-2 text-sm"
          >
            {gettext(
              "Receipts are turned on in the YooKassa shop (%{provider}). They are printed by our own cash desk, so a customer would get two receipts. Turn receipts off in the YooKassa account.",
              provider: @shop.fiscalization
            )}
          </p>
        </div>
      </section>

      <section
        :if={@settings.webhook_token}
        id="yookassa-webhook"
        class="space-y-2 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <h2 class="font-bold">{gettext("Webhook URL")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext(
            "Paste this URL in the YooKassa account, section Integration, Notifications. Turn on payment.waiting_for_capture, payment.succeeded, payment.canceled and refund.succeeded."
          )}
        </p>
        <code class="block break-all rounded bg-base-200 p-2 text-xs">
          {Yookassa.webhook_url(@settings.webhook_token)}
        </code>
      </section>

      <.live_component
        module={JournalComponent}
        id="yookassa-journal"
        provider={:yookassa}
        branch_id={nil}
      />
    </div>
    """
  end
end
