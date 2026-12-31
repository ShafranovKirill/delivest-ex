defmodule DelivestWeb.Staff.IntegrationLive.Zvonok do
  use DelivestWeb, :live_view
  import DelivestWeb.Staff.FoundationComponents, only: [form_section: 1, setting_row: 1]

  alias Delivest.Integrations.Zvonok
  alias DelivestWeb.Staff.IntegrationLive.{HealthComponent, JournalComponent, Presentation}

  on_mount {DelivestWeb.Hooks.Permission, "admin"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Sign-in by phone number"))
     |> assign_settings(Zvonok.get_settings())
     |> assign_context()}
  end

  @impl true
  def handle_event("validate", %{"zvonok" => params}, socket) do
    changeset =
      socket.assigns.settings
      |> Zvonok.change_settings(provider_params(params))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "zvonok"))}
  end

  def handle_event("save", %{"zvonok" => params}, socket) do
    case Zvonok.update_settings(socket.assigns.current_staff, provider_params(params)) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> assign_settings(settings)
         |> assign_context()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "zvonok-settings"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "zvonok"))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  defp omit_blank_key(%{"public_key" => ""} = params), do: Map.delete(params, "public_key")
  defp omit_blank_key(params), do: params

  defp provider_params(params) do
    fields = ~w(login_call_mode public_key campaign_id webhook_token)
    fields = if Zvonok.dev_tools?(), do: ["dev_skip_calls" | fields], else: fields
    params |> Map.take(fields) |> omit_blank_key()
  end

  defp assign_settings(socket, settings) do
    assign(socket,
      settings: settings,
      form: to_form(Zvonok.change_settings(settings), as: "zvonok")
    )
  end

  defp assign_context(socket) do
    assign(socket, context: Presentation.context(nil))
  end

  def staff_back_item(assigns) do
    path =
      if(
        assigns[:current_branch] && String.starts_with?(assigns[:current_path] || "", "/staff/b/"),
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
        gettext(
          "Customers sign in with a call via zvonok.com. The settings are shared by every branch."
        )
      }
    >
      <:actions>
        <.button
          variant="primary"
          type="submit"
          form="zvonok-settings"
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
        id="zvonok-health"
        provider={:zvonok}
        branch_id={nil}
        staff={@current_staff}
        context={@context}
      />

      <.form
        for={@form}
        id="zvonok-settings"
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <.form_section id="zvonok-connection" title={gettext("Connection")} layout="settings">
          <.link id="zvonok-checkout-policy" navigate={~p"/staff/franchise/auth"} class="link">{gettext(
            "Customer checkout sign-in policy"
          )}</.link>

          <.setting_row
            :if={Zvonok.dev_tools?()}
            id="zvonok-dev-calls"
            label={gettext("Dev: do not call, confirm sign-in instantly")}
            description={gettext("Only in the dev build. Turn off to test a real call from Zvonok.")}
            control_id="zvonok_dev_skip_calls"
            variant="switch"
          >
            <:control :let={described_by}>
              <.input
                field={@form[:dev_skip_calls]}
                type="checkbox"
                role="switch"
                class="staff-switch"
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>

          <.setting_row
            id="zvonok-call-mode"
            label={gettext("Sign-in call mode")}
            description={
              gettext(
                "Flash call: the customer enters the last 4 digits of the incoming number. Turn it on only if flash calls are enabled in your Zvonok campaign."
              )
            }
            control_id="zvonok_login_call_mode"
            variant="select"
          >
            <:control :let={described_by}>
              <.input
                field={@form[:login_call_mode]}
                type="select"
                options={[
                  {gettext("Customer calls us"), "inbound"},
                  {gettext("We flash-call the customer"), "flash"}
                ]}
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>

          <.setting_row id="zvonok-api-key" label={gettext("API key")} control_id="zvonok_public_key">
            <:control :let={described_by}>
              <.input
                field={@form[:public_key]}
                type="password"
                value=""
                autocomplete="new-password"
                placeholder={
                  if @settings.public_key not in [nil, ""],
                    do: gettext("Saved, enter a new one to replace it")
                }
                aria-describedby={described_by}
              />
            </:control>
          </.setting_row>
          <.setting_row
            id="zvonok-campaign"
            label={gettext("Campaign ID")}
            control_id="zvonok_campaign_id"
          >
            <:control :let={described_by}>
              <.input field={@form[:campaign_id]} type="text" aria-describedby={described_by} />
            </:control>
          </.setting_row>

          <.setting_row
            id="zvonok-webhook-token-row"
            label={gettext("Webhook token")}
            description={
              gettext(
                "Any secret string, it becomes part of the webhook URL. A random one is suggested, you can keep it."
              )
            }
            control_id="zvonok_webhook_token"
          >
            <:control :let={described_by}>
              <.input field={@form[:webhook_token]} type="text" aria-describedby={described_by} />
            </:control>
          </.setting_row>
        </.form_section>
      </.form>

      <section
        :if={@settings.webhook_token}
        id="zvonok-webhook"
        class="space-y-2 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <h2 class="font-bold">{gettext("Webhook for zvonok.com")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext(
            "Paste this URL as a whole into the postback of the zvonok.com campaign. {ct_call_id} and {ct_phone} are Zvonok macros, it fills them in by itself."
          )}
        </p>
        <code class="block break-all rounded bg-base-200 p-2 text-xs">
          {Zvonok.webhook_url(@settings.webhook_token)}
        </code>
      </section>

      <.live_component
        module={JournalComponent}
        id="zvonok-journal"
        provider={:zvonok}
        branch_id={nil}
      />
    </div>
    """
  end
end
