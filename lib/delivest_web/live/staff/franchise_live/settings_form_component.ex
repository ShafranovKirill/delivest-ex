defmodule DelivestWeb.Staff.FranchiseLive.SettingsFormComponent do
  use DelivestWeb, :live_component

  alias Delivest.Franchise
  alias Delivest.Features
  alias Delivest.Franchise.Rating
  alias Delivest.Identity
  alias DelivestWeb.Staff.FranchiseLive.{FranchiseHelpers, Sections}

  import DelivestWeb.Staff.FoundationComponents,
    only: [changeset_errors: 1, error_summary: 1, form_section: 1]

  @fields %{
    brand: ~w(name description primary_color dark_primary_color default_theme),
    communications: ~w(marketing_push_limit_count marketing_push_window_hours),
    seller: ~w(legal_form legal_name inn ogrn email phone legal_address),
    timezone: ~w(timezone),
    maintenance: ~w(maintenance_enabled),
    cutlery: ~w(cutlery_enabled),
    rating: []
  }

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign(
        marketing_push_available?:
          Features.enabled?("marketing_policies", :franchise) and
            Features.enabled?("notifications", :franchise)
      )

    if socket.assigns[:form],
      do: {:ok, socket},
      else:
        {:ok,
         socket
         |> assign_form(Franchise.change_settings(assigns.settings))
         |> assign_rating_form(Rating.current(:yandex))}
  end

  @impl true
  def handle_event("validate", %{"settings" => params}, socket) do
    params = Map.take(params, Map.fetch!(@fields, socket.assigns.section))

    changeset =
      socket.assigns.settings
      |> Franchise.change_settings(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"settings" => params}, socket) do
    params = Map.take(params, Map.fetch!(@fields, socket.assigns.section))

    case Franchise.update_settings(Identity.fresh_staff(socket.assigns.current_staff), params) do
      {:ok, settings} ->
        send(self(), {__MODULE__, {:saved, settings}})

        {:noreply,
         socket
         |> assign(settings: settings)
         |> assign_form(Franchise.change_settings(settings))
         |> push_event("staff:form-saved", %{id: "franchise-settings-form"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}

      {:error, :forbidden} ->
        {:noreply,
         put_flash(socket, :error, gettext("You don't have permission to perform this action."))}
    end
  end

  def handle_event("save_yandex_rating", %{"rating" => params}, socket) do
    case Franchise.update_yandex_rating(
           Identity.fresh_staff(socket.assigns.current_staff),
           params
         ) do
      {:ok, rating} ->
        {:noreply,
         socket
         |> assign_rating_form(rating)
         |> put_flash(:info, gettext("Yandex rating saved"))
         |> push_event("staff:form-saved", %{id: "franchise-yandex-rating-form"})}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Administrator access is required."))}

      {:error, _reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext("Enter a rating from 1 to 5 and a non-negative review count.")
         )}
    end
  end

  def handle_event("custom_dark_color", _params, socket),
    do: {:noreply, put_dark_color(socket, socket.assigns.color)}

  def handle_event("auto_dark_color", _params, socket),
    do: {:noreply, put_dark_color(socket, "")}

  defp put_dark_color(socket, value) do
    params = Map.put(socket.assigns.form.params, "dark_primary_color", value)

    changeset =
      socket.assigns.settings
      |> Franchise.change_settings(params)
      |> Map.put(:action, :validate)

    assign_form(socket, changeset)
  end

  defp assign_form(socket, changeset) do
    assign(socket,
      form: to_form(changeset, as: "settings"),
      color: Ecto.Changeset.get_field(changeset, :primary_color),
      dark_color: Ecto.Changeset.get_field(changeset, :dark_primary_color)
    )
  end

  defp assign_rating_form(socket, rating) do
    assign(socket,
      rating_form:
        to_form(
          %{
            "rating" => rating && rating.rating,
            "reviews_count" => rating && rating.reviews_count
          },
          as: :rating
        )
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.form
        :if={@section != :rating}
        for={@form}
        id="franchise-settings-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty="save"
        phx-submit="save"
        class="space-y-6"
      >
        <.error_summary
          id="franchise-settings-error-summary"
          errors={changeset_errors(@form.source)}
          form_name={@form.name}
        />
        <.form_section
          :if={@section == :cutlery}
          id="franchise-cutlery-settings"
          title={Sections.describe(:cutlery).title}
        >
          <.input
            field={@form[:cutlery_enabled]}
            type="checkbox"
            role="switch"
            class="staff-switch"
            label={gettext("Cutlery with orders")}
          />
          <p class="text-sm text-base-content/60">
            {gettext(
              "Free: one set per started 1,000 ₽ of food after discounts, excluding delivery. Customers can change the quantity, including to 0."
            )}
          </p>
        </.form_section>
        <.form_section
          :if={@section == :maintenance}
          id="franchise-maintenance-settings"
          title={Sections.describe(:maintenance).title}
        >
          <.input
            field={@form[:maintenance_enabled]}
            type="checkbox"
            role="switch"
            class="staff-switch"
            label={gettext("Maintenance on all storefronts")}
          />
          <p class="text-sm text-base-content/60">
            {gettext(
              "Existing orders and staff tools remain available. New orders through the public storefront are paused."
            )}
          </p>
        </.form_section>
        <.form_section
          :if={@section == :brand}
          id="franchise-brand-settings"
          title={Sections.describe(:brand).title}
        >
          <.input field={@form[:name]} type="text" label={gettext("Name")} maxlength="60" />

          <.input
            field={@form[:description]}
            type="textarea"
            rows="2"
            label={gettext("Site description for search engines")}
            maxlength="300"
          />
          <.input
            field={@form[:default_theme]}
            type="select"
            label={gettext("Default theme")}
            options={[
              {gettext("Light theme"), "light"},
              {gettext("Dark theme"), "dark"}
            ]}
          />

          <div class="space-y-2">
            <span class="text-sm font-medium">{gettext("Primary color")}</span>
            <div class="flex flex-wrap items-center gap-3">
              <input
                type="color"
                name="settings[primary_color]"
                id="franchise-color"
                value={@color}
                class="h-10 w-16 cursor-pointer rounded-field border border-base-300 bg-base-100 p-1"
              />
              <span class="font-mono text-sm uppercase">{@color}</span>
              <span
                id="franchise-color-preview"
                class="rounded-full px-5 py-2 text-sm font-semibold text-white"
                style={"background-color: #{@color}"}
              >
                {gettext("Place order")}
              </span>
            </div>
            <p
              :if={!FranchiseHelpers.readable_on_white?(@color)}
              id="franchise-color-warning"
              class="text-xs text-warning"
            >
              {gettext("White text is hard to read on this color. Choose a darker one.")}
            </p>
            <p
              :for={error <- @form[:primary_color].errors}
              class="text-xs text-error"
            >
              {translate_error(error)}
            </p>
          </div>

          <div id="franchise-dark-color" class="space-y-2">
            <span class="text-sm font-medium">{gettext("Color in the dark theme")}</span>
            <div :if={is_nil(@dark_color)} class="flex flex-wrap items-center gap-3">
              <input type="hidden" name="settings[dark_primary_color]" value="" />
              <span class="text-sm text-base-content/60">
                {gettext("Picked automatically from the primary color so it reads well.")}
              </span>
              <button
                type="button"
                id="franchise-dark-color-custom"
                phx-click="custom_dark_color"
                phx-target={@myself}
                class="staff-button staff-button-sm staff-button-ghost"
              >
                {gettext("Choose my own")}
              </button>
            </div>
            <div :if={@dark_color} class="flex flex-wrap items-center gap-3">
              <input
                type="color"
                name="settings[dark_primary_color]"
                id="franchise-dark-color-input"
                value={@dark_color}
                class="h-10 w-16 cursor-pointer rounded-field border border-base-300 bg-base-100 p-1"
              />
              <span class="font-mono text-sm uppercase">{@dark_color}</span>
              <span
                id="franchise-dark-color-preview"
                class="flex items-center gap-3 rounded-full bg-[#17171b] py-1 pl-4 pr-1"
              >
                <span class="text-sm font-semibold" style={"color: #{@dark_color}"}>
                  {gettext("Delivery")}
                </span>
                <span
                  class="rounded-full px-4 py-1.5 text-sm font-semibold text-white"
                  style={"background-color: #{@dark_color}"}
                >
                  {gettext("Place order")}
                </span>
              </span>
              <button
                type="button"
                id="franchise-dark-color-auto"
                phx-click="auto_dark_color"
                phx-target={@myself}
                class="staff-button staff-button-sm staff-button-ghost"
              >
                {gettext("Pick automatically")}
              </button>
            </div>
            <p :if={@dark_color} class="text-xs text-base-content/60">
              {gettext(
                "If the color is hard to read on a dark background, the site makes it lighter."
              )}
            </p>
            <p
              :for={error <- @form[:dark_primary_color].errors}
              class="text-xs text-error"
            >
              {translate_error(error)}
            </p>
          </div>
        </.form_section>

        <.form_section
          :if={@section == :communications}
          id="franchise-loyalty-settings"
          title={Sections.describe(:communications).title}
        >
          <p :if={not @marketing_push_available?} class="text-sm text-base-content/70">
            {gettext("Push limits require marketing policies and customer notifications.")}
            <.link
              :if={Identity.can?(@current_staff, "admin")}
              navigate={~p"/staff/settings/features"}
              class="link"
            >
              {gettext("Capabilities")}
            </.link>
          </p>
          <div
            :if={@marketing_push_available?}
            id="marketing-push-frequency"
            class="space-y-3"
          >
            <p class="text-sm text-base-content/60">
              {gettext(
                "The limit applies to each customer across all branches. A Push with an unknown delivery result counts toward the limit. Rewards and messages on the site are unaffected."
              )}
            </p>
            <div class="grid sm:grid-cols-2 gap-4">
              <.input
                field={@form[:marketing_push_limit_count]}
                type="number"
                min="1"
                max="100"
                label={gettext("Maximum marketing push messages")}
              />
              <.input
                field={@form[:marketing_push_window_hours]}
                type="number"
                min="1"
                max="720"
                label={gettext("Rolling window, hours")}
              />
            </div>
          </div>
        </.form_section>

        <.form_section
          :if={@section == :timezone}
          id="franchise-timezone-settings"
          title={gettext("Time zone")}
        >
          <.input
            field={@form[:timezone]}
            type="select"
            label={gettext("Time zone")}
            options={DelivestWeb.Staff.TimezoneOptions.options()}
          />
        </.form_section>

        <.form_section
          :if={@section == :seller}
          id="franchise-seller-settings"
          title={Sections.describe(:seller).title}
        >
          <div class="grid grid-cols-1 sm:grid-cols-[8rem_1fr] gap-x-3">
            <.input
              field={@form[:legal_form]}
              type="text"
              label={gettext("Legal form")}
              placeholder={gettext("LLC")}
              maxlength="20"
            />
            <.input
              field={@form[:legal_name]}
              type="text"
              label={gettext("Legal name")}
              maxlength="200"
            />
          </div>
          <div class="grid grid-cols-1 sm:grid-cols-2 gap-x-3">
            <.input field={@form[:inn]} type="text" label={gettext("INN")} inputmode="numeric" />
            <.input
              field={@form[:ogrn]}
              type="text"
              label={gettext("OGRN / OGRNIP")}
              inputmode="numeric"
            />
            <.input field={@form[:email]} type="email" label={gettext("Email for requests")} />
            <.input field={@form[:phone]} type="tel" label={gettext("Phone for requests")} />
          </div>
          <.input
            field={@form[:legal_address]}
            type="textarea"
            rows="2"
            label={gettext("Legal address")}
            maxlength="300"
          />
        </.form_section>

        <div
          :if={@section != :communications || @marketing_push_available?}
          class="flex justify-end border-t border-base-300 py-4"
        >
          <button
            type="submit"
            data-staff-save="edit"
            class="staff-button staff-button-primary"
            phx-disable-with={gettext("Saving...")}
          >
            {gettext("Save")}
          </button>
        </div>
      </.form>
      <section
        :if={@section == :rating and Identity.can?(@current_staff, "admin")}
        id="franchise-yandex-rating"
        class="mt-6 rounded-box border border-base-300 bg-base-100 p-5 space-y-3"
      >
        <h2 class="font-semibold">{gettext("Yandex rating")}</h2>
        <p class="text-sm text-base-content/70">
          {gettext(
            "Automatic Yandex rating import is unavailable. Enter the rating and review count manually. The values are published for 7 days."
          )}
        </p>
        <.form
          for={@rating_form}
          id="franchise-yandex-rating-form"
          phx-target={@myself}
          data-staff-dirty="save"
          phx-submit="save_yandex_rating"
          class="grid gap-3 sm:grid-cols-2"
        >
          <.input
            field={@rating_form[:rating]}
            type="number"
            step="0.1"
            min="1"
            max="5"
            label={gettext("Rating (1–5)")}
          />
          <.input
            field={@rating_form[:reviews_count]}
            type="number"
            step="1"
            min="0"
            label={gettext("Review count")}
          />
          <button type="submit" class="staff-button staff-button-primary sm:col-span-2">{gettext(
            "Save rating"
          )}</button>
        </.form>
      </section>
    </div>
    """
  end
end
