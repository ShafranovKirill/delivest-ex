defmodule DelivestWeb.Staff.FranchiseLive.Android do
  use DelivestWeb, :live_view

  alias Delivest.Mobile.Registry

  on_mount {DelivestWeb.Hooks.Permission, "franchise.update"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Android-приложение",
       can_edit: Registry.editing_allowed?(socket.assigns.current_staff),
       trusted_domains: Registry.trusted_domains()
     )
     |> load("production")}
  end

  @impl true
  def handle_event("environment", %{"environment" => environment}, socket)
      when environment in ["test", "production"],
      do: {:noreply, load(socket, environment)}

  def handle_event("save", %{"application" => params}, socket) do
    %{current_staff: actor, app: app} = socket.assigns

    attrs =
      Map.update(params, "certificate_fingerprints", [], fn values ->
        if is_binary(values),
          do: values |> String.upcase() |> String.split(~r/[\s,]+/, trim: true),
          else: []
      end)

    case Registry.save(actor, app.environment, app.registry_revision || 0, attrs) do
      {:ok, _app} ->
        {:noreply, socket |> load(app.environment) |> put_flash(:info, "Регистрация сохранена.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, %{changeset | action: :validate})}

      {:error, :stale} ->
        {:noreply,
         socket
         |> load(app.environment)
         |> put_flash(:error, "Регистрацию изменили. Проверьте обновлённые поля.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Не удалось сохранить регистрацию.")}
    end
  end

  defp load(socket, environment) do
    app = Registry.get_registration(environment)

    socket
    |> assign(app: app, conflicts: Registry.isolation_conflicts(app))
    |> assign_form(Registry.change(app))
  end

  defp assign_form(socket, changeset) do
    form = to_form(changeset, as: :application)
    fingerprints = Enum.join(form[:certificate_fingerprints].value || [], "\n")
    assign(socket, form: form, fingerprints: fingerprints)
  end

  def staff_back_item(_assigns) do
    path = ~p"/staff/franchise"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle="Регистрация для всех филиалов франшизы"
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="android-registration" class="mx-auto max-w-3xl space-y-6 p-4 sm:p-6">
      <div
        id="android-profiles"
        role="tablist"
        aria-label="Профиль Android"
        class="foundation-section-nav staff-tabs staff-tabs-box w-fit max-w-full flex-nowrap"
        phx-hook=".AndroidProfileTabs"
      >
        <.button
          :for={
            {environment, label} <- [{"production", "Рабочий профиль"}, {"test", "Тестовый профиль"}]
          }
          id={"android-profile-#{environment}"}
          phx-click="environment"
          phx-value-environment={environment}
          type="button"
          role="tab"
          aria-controls="android-current-profile"
          aria-selected={to_string(@app.environment == environment)}
          tabindex={if(@app.environment == environment, do: 0, else: -1)}
          class={["staff-tab", @app.environment == environment && "staff-tab-active"]}
        >
          {label}
        </.button>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".AndroidProfileTabs">
        export default {
          mounted() {
            this.selectTab = (event) => {
              const tabs = [...this.el.querySelectorAll('[role="tab"]')];
              const index = tabs.indexOf(event.target);
              const destinations = { ArrowLeft: (index + tabs.length - 1) % tabs.length,
                ArrowRight: (index + 1) % tabs.length, Home: 0, End: tabs.length - 1 };
              const destination = destinations[event.key];
              if (index < 0 || destination === undefined) return;
              event.preventDefault();
              tabs[destination].focus();
              tabs[destination].click();
            };
            this.el.addEventListener("keydown", this.selectTab);
          },
          destroyed() {
            this.el.removeEventListener("keydown", this.selectTab);
          },
        };
      </script>

      <div
        id="android-current-profile"
        role="tabpanel"
        aria-labelledby={"android-profile-#{@app.environment}"}
        class="space-y-4"
      >
        <h2 class="text-lg font-semibold">
          {if @app.environment == "production", do: "Рабочий профиль", else: "Тестовый профиль"}
        </h2>
        <p :if={@app.app_id} class="break-all text-sm">
          App ID {@app.app_id} · ревизия {@app.registry_revision}
        </p>
        <p :if={!@app.app_id && !@can_edit}>Регистрация отсутствует.</p>
        <div
          :if={@conflicts != []}
          id="android-registration-conflicts"
          role="alert"
          class="staff-alert staff-alert-warning"
        >
          <div>
            <p>
              Для изоляции окружений измените совпадающие значения или отключите конфликтующий профиль.
            </p>
            <ul class="list-disc ps-5">
              <li :for={{field, environment} <- @conflicts}>
                {conflict_field(field)} совпадает с {if environment == "production",
                  do: "рабочим",
                  else: "тестовым"} профилем.
              </li>
            </ul>
          </div>
        </div>

        <.form
          :if={@app.app_id || @can_edit}
          for={@form}
          id="android-registration-form"
          phx-submit="save"
          class="space-y-4 rounded-box border border-base-300 bg-base-100 p-4 sm:p-6"
        >
          <fieldset disabled={!@can_edit} class="space-y-4">
            <.input field={@form[:brand]} label="Бренд" />
            <.input field={@form[:application_id]} label="Android package" />
            <.input
              field={@form[:api_domain]}
              type="select"
              options={@trusted_domains}
              prompt="Выберите домен"
              label="Домен API"
            />
            <.input
              field={@form[:links_domain]}
              type="select"
              options={@trusted_domains}
              prompt="Выберите домен"
              label="Домен ссылок"
            />
            <.input
              field={@form[:certificate_fingerprints]}
              value={@fingerprints}
              type="textarea"
              label="Отпечатки сертификатов SHA-256"
            />
            <.input
              field={@form[:push_project_id]}
              label="Публичный ID проекта RuStore Push"
            />
            <.input field={@form[:rustore_url]} type="url" label="Ссылка на RuStore" />
            <.input
              field={@form[:published_version]}
              label="Подтверждённая опубликованная версия"
            />
            <.input
              field={@form[:active]}
              type="checkbox"
              label="Регистрация активна"
            />
            <.button
              :if={@can_edit}
              type="submit"
              variant="primary"
              data-staff-save="edit"
              phx-disable-with="Сохранение…"
            >Сохранить</.button>
          </fieldset>
        </.form>
      </div>
    </section>
    """
  end

  defp conflict_field(:api_domain), do: "Домен API"
  defp conflict_field(:links_domain), do: "Домен ссылок"
  defp conflict_field(:push_project_id), do: "ID проекта RuStore Push"
end
