defmodule DelivestWeb.Staff.FranchiseLive.CheckoutSignInComponent do
  use DelivestWeb, :live_component

  alias Delivest.Franchise.{CheckoutSignIn, SettingsStore}
  alias Delivest.Identity
  alias Delivest.Integrations.Zvonok

  @impl true
  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> load_policy()}
  end

  @impl true
  def handle_event("save", %{"checkout" => %{"mode" => mode}}, socket) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    case CheckoutSignIn.configure(staff, mode) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> load_policy()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "checkout-sign-in-form"})}

      {:error, reason} ->
        message =
          case reason do
            :not_configured -> gettext("Configure phone sign-in in Zvonok first.")
            :forbidden -> gettext("Permission denied")
            _ -> gettext("Could not save the sign-in policy.")
          end

        {:noreply,
         socket
         |> assign(form: to_form(%{"mode" => mode}, as: "checkout"))
         |> put_flash(:error, message)
         |> push_event("staff:form-failed", %{id: "checkout-sign-in-form"})}
    end
  end

  defp load_policy(socket) do
    provider = Zvonok.get_settings()
    mode = CheckoutSignIn.mode(SettingsStore.get_uncached(), provider)

    assign(socket,
      form: to_form(%{"mode" => mode}, as: "checkout"),
      provider_enabled: provider.enabled,
      provider_configured: Zvonok.Settings.complete?(provider),
      admin: Identity.can?(socket.assigns.current_staff, "admin")
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="franchise-auth-settings">
      <.form
        id="checkout-sign-in-form"
        for={@form}
        phx-target={@myself}
        phx-submit="save"
        data-staff-dirty="save"
        class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
      >
        <label class="block space-y-1" for="checkout-sign-in-mode">
          <span>{gettext("Checkout sign-in across all branches")}</span>
          <select id="checkout-sign-in-mode" name={@form[:mode].name} class="staff-select w-full">
            <option
              :for={
                {value, label} <- [
                  {"guest", gettext("Guest checkout only")},
                  {"optional", gettext("Sign-in is optional")},
                  {"required", gettext("Sign-in is required")}
                ]
              }
              value={value}
              selected={@form[:mode].value == value}
              disabled={
                (not @provider_configured and
                   (value == "required" or (value == "optional" and not @provider_enabled))) or
                  (not @admin and
                     ((value == "guest" and @provider_enabled) or
                        (value != "guest" and not @provider_enabled)))
              }
            >
              {label}
            </option>
          </select>
        </label>
        <p class="text-sm text-base-content/70">
          {if @provider_configured,
            do: gettext("Phone sign-in provider is configured."),
            else: gettext("Configure phone sign-in in Zvonok first.")}
        </p>
        <p class="text-sm text-base-content/70">
          {gettext("Guest-only checkout signs out existing customers.")}
        </p>
        <.link :if={@admin} navigate={~p"/staff/integrations/zvonok"} class="link">
          {gettext("Configure Zvonok")}
        </.link>
        <div>
          <button class="staff-button staff-button-primary" type="submit" data-staff-save="edit">
            {gettext("Save")}
          </button>
        </div>
      </.form>
    </section>
    """
  end
end
