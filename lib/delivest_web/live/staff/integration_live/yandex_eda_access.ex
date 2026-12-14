defmodule DelivestWeb.Staff.IntegrationLive.YandexEdaAccess do
  use DelivestWeb, :html

  alias Delivest.Integrations.YandexEda
  alias Delivest.Integrations.YandexEda.Settings

  attr :settings, Settings, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :dialog_open, :boolean, required: true
  attr :error, :string, default: nil

  def access(assigns) do
    ~H"""
    <section
      id="yandex-eda-access"
      class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
    >
      <div>
        <h2 class="font-bold">{gettext("Access for Yandex")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext(
            "Shared by every branch. Give the address, the client id and the secret to the Yandex Eda manager."
          )}
        </p>
      </div>

      <dl :if={Settings.credentials?(@settings)} class="grid gap-3 text-sm sm:grid-cols-[10rem_1fr]">
        <dt class="text-base-content/60">{gettext("Address")}</dt>
        <dd><code id="yandex-eda-base-url" class="break-all">{YandexEda.base_url()}</code></dd>
        <dt class="text-base-content/60">{gettext("Client ID (client_id)")}</dt>
        <dd><code id="yandex-eda-client-id" class="break-all">{@settings.client_id}</code></dd>
        <dt class="text-base-content/60">{gettext("Client secret (client_secret)")}</dt>
        <dd>
          <details data-slot="collapsible">
            <summary class="cursor-pointer text-sm">{gettext("Show secret")}</summary>
            <code id="yandex-eda-client-secret" class="break-all">{@settings.client_secret}</code>
          </details>
        </dd>
      </dl>

      <button
        id="yandex-eda-rotate"
        type="button"
        class="staff-button staff-button-sm"
        phx-click={if Settings.credentials?(@settings), do: "open_rotation", else: "rotate"}
        phx-disable-with={gettext("Saving...")}
      >
        <.icon name="hero-key" class="size-4" />
        {if Settings.credentials?(@settings),
          do: gettext("Generate a new secret"),
          else: gettext("Generate access")}
      </button>

      <dialog
        :if={@dialog_open}
        id="yandex-eda-rotation-dialog"
        role="alertdialog"
        aria-labelledby="yandex-eda-rotation-title"
        aria-describedby="yandex-eda-rotation-description"
        phx-mounted={JS.ignore_attributes("open") |> JS.dispatch("staff:open-dialog")}
        class="staff-confirm"
      >
        <div data-slot="dialog-content" class="staff-card w-full max-w-md space-y-4 p-5">
          <h3 id="yandex-eda-rotation-title" class="text-lg font-semibold">
            {gettext("Generate a new secret")}
          </h3>
          <p id="yandex-eda-rotation-description" class="text-sm text-base-content/70">
            {gettext("Yandex will lose access until it gets the new secret. Continue?")}
          </p>
          <p :if={@error} role="alert" class="text-sm text-error">{@error}</p>
          <form
            id="yandex-eda-rotation-confirm"
            phx-submit="rotate"
            class="flex flex-wrap justify-end gap-2"
          >
            <button
              type="button"
              phx-click="close_rotation"
              data-staff-dialog-cancel
              class="staff-button staff-button-outline"
            >
              {gettext("Cancel")}
            </button>
            <button
              type="submit"
              class="staff-button staff-button-danger"
              phx-disable-with={gettext("Saving...")}
            >
              {gettext("Generate a new secret")}
            </button>
          </form>
        </div>
      </dialog>

      <.form
        for={@form}
        id="yandex-eda-shared"
        data-staff-dirty="save"
        phx-submit="save_shared"
        class="space-y-4"
      >
        <p class="text-sm text-base-content/60">
          {gettext("Yandex gives these to ask it to reload the menu right after changes.")}
        </p>
        <div class="grid gap-4 sm:grid-cols-3">
          <.input
            field={@form[:partner_name]}
            type="text"
            label={gettext("Partner name (Partner-Name)")}
          />
          <.input
            field={@form[:push_client_id]}
            type="text"
            label={gettext("Client ID (client_id)")}
          />
          <.input
            field={@form[:push_client_secret]}
            type="password"
            value=""
            autocomplete="new-password"
            placeholder={
              if @settings.push_client_secret not in [nil, ""],
                do: gettext("Saved, enter a new one to replace it")
            }
            label={gettext("Client secret (client_secret)")}
          />
        </div>
        <div class="flex justify-end">
          <button
            type="submit"
            class="staff-button staff-button-primary"
            phx-disable-with={gettext("Saving...")}
          >
            {gettext("Save")}
          </button>
        </div>
      </.form>
    </section>
    """
  end
end
