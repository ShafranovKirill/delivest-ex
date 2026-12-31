defmodule DelivestWeb.Staff.IntegrationLive.Frontpad do
  use DelivestWeb, :live_view

  alias Delivest.{Identity, Net}
  alias Delivest.Integrations.Crm
  alias Delivest.Integrations.Crm.Certificates

  alias Delivest.Integrations.Crm.{
    AcceptPrice,
    BranchSettings,
    Catalog,
    FrontpadStopRefresh,
    StopSync
  }

  alias Delivest.Integrations.{Availability, Frontpad}
  alias Delivest.Net.SharedOwnership
  alias DelivestWeb.Staff.IntegrationLive.{HealthComponent, JournalComponent, Presentation}
  alias DelivestWeb.Staff.Formatters
  alias DelivestWeb.Staff.IntegrationLive.Frontpad.{CatalogComponents, Setup, StopRefresh}

  on_mount {DelivestWeb.Hooks.Permission, "integrations.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id

    if connected?(socket), do: Phoenix.PubSub.subscribe(Delivest.PubSub, Crm.topic(branch_id))

    {:ok,
     socket
     |> assign(
       page_title: "Frontpad",
       can_edit_branch: Identity.can?(socket.assigns.current_staff, "integrations.update"),
       can_accept_price: Identity.can?(socket.assigns.current_staff, "products.update"),
       accepting_price: nil,
       accepting_price_value: nil,
       certificate_code: "",
       certificate_result: nil,
       certificate_error: nil,
       query: "",
       refresh_timer: nil,
       stop_refresh_timer: nil,
       stop_subscribed: false,
       stop_refresh: FrontpadStopRefresh.state(branch_id),
       stop_sync: stop_result(branch_id)
     )
     |> load_settings()
     |> load_catalog()
     |> assign_context()
     |> then(&assign(&1, tab: if(api_key?(&1.assigns.crm), do: :check, else: :settings)))
     |> track_stop_refresh()}
  end

  @impl true
  def handle_event("refresh", _params, socket) do
    case Catalog.refresh(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id,
           :frontpad
         ) do
      {:ok, _snapshot} ->
        {:noreply,
         socket |> load_catalog() |> put_flash(:info, gettext("Products received from Frontpad"))}

      {:error, {:too_early, _available_at}} ->
        {:noreply, socket |> load_catalog() |> put_flash(:error, gettext("Too early to update"))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refresh_error(reason))}
    end
  end

  def handle_event("accept_price", %{"product_id" => id}, socket) do
    issue =
      Enum.find(socket.assigns.issues, &(&1.product_id == id and &1.type == :price_mismatch))

    with nil <- socket.assigns.accepting_price,
         true <- socket.assigns.can_accept_price,
         %{crm_price: shown_price} <- issue do
      staff = socket.assigns.current_staff
      branch_id = socket.assigns.current_branch.id

      {:noreply,
       socket
       |> assign(accepting_price: id, accepting_price_value: shown_price)
       |> start_async({:accept_price, id}, fn ->
         AcceptPrice.run(staff, branch_id, id, shown_price)
       end)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("sync_stops", _params, socket) do
    case FrontpadStopRefresh.request(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id
         ) do
      {:ok, :disabled} ->
        {:noreply,
         socket |> assign(stop_sync: nil) |> put_flash(:info, gettext("Stop list sync is off"))}

      {:ok, :throttled} ->
        {:noreply,
         put_flash(socket, :info, "Повторное обновление пока недоступно, подождите минуту")}

      {:ok, _status} ->
        {:noreply,
         socket
         |> assign(stop_refresh: FrontpadStopRefresh.state(socket.assigns.current_branch.id))
         |> track_stop_refresh()}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           if(reason == :forbidden, do: gettext("Permission denied"), else: refresh_error(reason))
         )}
    end
  end

  def handle_event("tab", %{"tab" => tab}, socket)
      when tab in ~w(settings check products certificates journal),
      do: {:noreply, assign(socket, tab: String.to_existing_atom(tab))}

  def handle_event("certificate_change", %{"certificate" => %{"code" => code}}, socket)
      when is_binary(code),
      do:
        {:noreply,
         assign(socket, certificate_code: code, certificate_result: nil, certificate_error: nil)}

  def handle_event("certificate_change", _params, socket), do: {:noreply, socket}

  def handle_event("certificate_check", %{"certificate" => %{"code" => code}}, socket)
      when is_binary(code) do
    case Certificates.verify(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id,
           "frontpad",
           code,
           "integrations.read"
         ) do
      {:ok, result, _token} ->
        {:noreply,
         assign(socket,
           certificate_code: code,
           certificate_result: result,
           certificate_error: nil
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           certificate_code: code,
           certificate_result: nil,
           certificate_error: certificate_error(reason)
         )}
    end
  end

  def handle_event("certificate_check", _params, socket),
    do: {:noreply, assign(socket, certificate_error: certificate_error(:invalid_code))}

  def handle_event("search", %{"q" => query}, socket),
    do: {:noreply, assign(socket, query: query)}

  def handle_event("validate", %{"crm" => params}, socket) do
    changeset =
      socket.assigns.crm
      |> Crm.change_branch_settings(settings_params(params, socket.assigns))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "crm"))}
  end

  def handle_event("save", %{"crm" => params}, socket) do
    case Crm.update_branch_settings(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id,
           settings_params(params, socket.assigns)
         ) do
      {:ok, crm} ->
        {:noreply,
         socket
         |> assign_settings(crm)
         |> assign_context()
         |> put_flash(:info, gettext("Settings saved"))
         |> push_event("staff:form-saved", %{id: "frontpad-settings"})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(Map.put(changeset, :action, :update), as: "crm"))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Please check the highlighted fields"))}
    end
  end

  def handle_event("toggle_sending", _params, socket) do
    crm = Crm.get_branch_settings(socket.assigns.current_branch.id)
    enabled? = BranchSettings.active_provider(crm) == :frontpad

    cond do
      not socket.assigns.can_edit_branch ->
        {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

      not enabled? and not Crm.configured?(crm, :frontpad) ->
        {:noreply, put_flash(socket, :error, gettext("Save the Frontpad API key first"))}

      not enabled? and (crm.sources || []) == [] ->
        {:noreply, put_flash(socket, :error, gettext("Choose order sources first"))}

      true ->
        attrs =
          if enabled?,
            do: %{"enabled" => false},
            else: %{"enabled" => true, "provider" => "frontpad"}

        case Crm.update_branch_settings(
               socket.assigns.current_staff,
               socket.assigns.current_branch.id,
               attrs
             ) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> assign_settings(updated)
             |> assign_context()
             |> put_flash(
               :info,
               if(enabled?, do: gettext("Sending disabled"), else: gettext("Sending enabled"))
             )}

          _ ->
            {:noreply, put_flash(socket, :error, gettext("Could not change sending state"))}
        end
    end
  end

  @impl true
  def handle_info(:refresh_available, socket),
    do: {:noreply, socket |> assign(refresh_timer: nil) |> assign_available_at()}

  def handle_info(:stop_refresh_tick, socket) do
    state = FrontpadStopRefresh.state(socket.assigns.current_branch.id)

    {:noreply,
     socket
     |> assign(stop_refresh_timer: nil)
     |> apply_stop_refresh(state)
     |> track_stop_refresh()}
  end

  def handle_info({:crm_settings_changed, branch_id}, socket)
      when branch_id == socket.assigns.current_branch.id do
    {:noreply,
     socket
     |> load_settings()
     |> assign_context()
     |> assign(stop_refresh: FrontpadStopRefresh.state(branch_id))
     |> track_stop_refresh()}
  end

  def handle_info({:frontpad_stop_refresh, state}, socket) do
    if state.branch_id == socket.assigns.current_branch.id do
      {:noreply, socket |> apply_stop_refresh(state) |> track_stop_refresh()}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp apply_stop_refresh(socket, nil) do
    assign(socket,
      stop_refresh: nil,
      stop_sync: StopSync.last(socket.assigns.current_branch.id)
    )
  end

  defp apply_stop_refresh(socket, state) do
    previous_status = socket.assigns.stop_refresh && socket.assigns.stop_refresh.status

    socket =
      socket
      |> assign(stop_refresh: state, stop_sync: stop_result(state.branch_id))

    if previous_status != state.status do
      case state.status do
        "success" -> put_flash(socket, :info, gettext("Stop list updated"))
        "failed" -> put_flash(socket, :error, "Не удалось обновить стоп-лист Frontpad")
        _ -> socket
      end
    else
      socket
    end
  end

  defp track_stop_refresh(socket) do
    pending? =
      !!(socket.assigns.stop_refresh &&
           socket.assigns.stop_refresh.status in ~w(queued running retrying))

    socket =
      cond do
        connected?(socket) and pending? and not socket.assigns.stop_subscribed ->
          Phoenix.PubSub.subscribe(
            Delivest.PubSub,
            FrontpadStopRefresh.topic(socket.assigns.current_branch.id)
          )

          assign(socket, stop_subscribed: true)

        socket.assigns.stop_subscribed and not pending? ->
          Phoenix.PubSub.unsubscribe(
            Delivest.PubSub,
            FrontpadStopRefresh.topic(socket.assigns.current_branch.id)
          )

          assign(socket, stop_subscribed: false)

        true ->
          socket
      end

    timer = socket.assigns.stop_refresh_timer

    cond do
      connected?(socket) and pending? and is_nil(timer) ->
        assign(socket, stop_refresh_timer: Process.send_after(self(), :stop_refresh_tick, 5_000))

      not pending? and timer ->
        Process.cancel_timer(timer)
        assign(socket, stop_refresh_timer: nil)

      true ->
        socket
    end
  end

  defp stop_result(branch_id) do
    case FrontpadStopRefresh.state(branch_id) do
      %{last_success_at: %DateTime{} = at} = state ->
        %{synced_at: at, stopped: state.last_good_count, unlinked: state.last_good_unlinked || []}

      _ ->
        StopSync.last(branch_id)
    end
  end

  @impl true
  def handle_async({:accept_price, id}, result, socket) do
    expected_price = socket.assigns.accepting_price_value
    socket = assign(socket, accepting_price: nil, accepting_price_value: nil)

    socket =
      case result do
        {:ok, {:ok, :unchanged}} ->
          socket
          |> load_catalog()
          |> put_flash(:info, gettext("Price is already up to date"))

        {:ok, {:ok, _product}} ->
          socket
          |> load_catalog()
          |> put_flash(:info, gettext("Price accepted from Frontpad"))

        {:ok, {:error, {:price_changed, price}}} ->
          issues =
            Enum.map(socket.assigns.issues, fn
              %{product_id: ^id} = issue -> %{issue | crm_price: price}
              issue -> issue
            end)

          socket
          |> assign(issues: issues)
          |> put_flash(
            :error,
            gettext("Frontpad price changed. Review the new price and try again.")
          )

        {:ok, {:error, :shared_product}} ->
          put_flash(
            socket,
            :error,
            gettext(
              "This product is shared by branches. Its price cannot be changed for one branch."
            )
          )

        {:ok, {:error, :forbidden}} ->
          put_flash(socket, :error, gettext("Permission denied"))

        {:exit, _reason} ->
          if accepted_after_exit?(socket, id, expected_price) do
            socket
            |> load_catalog()
            |> put_flash(:info, gettext("Price accepted from Frontpad"))
          else
            put_flash(socket, :error, gettext("Could not accept the price. Try again later."))
          end

        _ ->
          put_flash(socket, :error, gettext("Could not accept the price. Try again later."))
      end

    {:noreply, socket}
  end

  defp accepted_after_exit?(socket, id, price) when is_integer(price) do
    branch_id = socket.assigns.current_branch.id

    with :ok <- Identity.authorize(socket.assigns.current_staff, "products.update", branch_id),
         :ok <- Identity.authorize(socket.assigns.current_staff, "integrations.read", branch_id),
         {:ok, product} <- Net.get_branch_product(branch_id, id) do
      product.price == price
    else
      _ -> false
    end
  end

  defp accepted_after_exit?(_, _, _), do: false

  defp load_settings(socket),
    do: assign_settings(socket, Crm.get_branch_settings(socket.assigns.current_branch.id))

  defp assign_settings(socket, crm) do
    active_provider = BranchSettings.active_provider(crm)
    crm = prefill(crm, active_provider)

    assign(socket,
      crm: crm,
      availability: Availability.crm(crm, :frontpad),
      active_provider: active_provider,
      form: to_form(Crm.change_branch_settings(crm), as: "crm")
    )
  end

  defp assign_context(socket) do
    assign(socket, context: Presentation.context(socket.assigns.current_branch.id))
  end

  defp prefill(%BranchSettings{} = crm, active_provider),
    do: %{crm | enabled: active_provider == :frontpad, frontpad: prefill_frontpad(crm.frontpad)}

  defp prefill_frontpad(nil), do: prefill_frontpad(%Frontpad.Settings{})

  defp prefill_frontpad(%Frontpad.Settings{} = settings),
    do: %{
      settings
      | statuses: settings.statuses || %Frontpad.StatusCodes{},
        payments: settings.payments || %Frontpad.PaymentCodes{},
        tags: settings.tags || %Frontpad.TagCodes{}
    }

  defp settings_params(params, _assigns), do: Map.drop(params, ["provider", "enabled"])

  defp load_catalog(socket) do
    branch_id = socket.assigns.current_branch.id
    snapshot = Catalog.get_snapshot(branch_id, :frontpad)

    socket
    |> assign(saved_snapshot: snapshot)
    |> assign_catalog(snapshot)
    |> assign_available_at()
  end

  defp assign_catalog(socket, snapshot) do
    branch_id = socket.assigns.current_branch.id

    issues = Catalog.issues(branch_id, snapshot)

    mismatch_ids =
      issues
      |> Enum.filter(&(&1.type == :price_mismatch))
      |> Enum.map(& &1.product_id)

    shared_products = shared_product_ids(mismatch_ids)

    socket
    |> assign(snapshot: snapshot, issues: issues, shared_products: shared_products)
  end

  @doc false
  def shared_product_ids(ids) do
    owners = SharedOwnership.branches_by_id("Product", ids)
    ids |> Enum.filter(&(length(Map.fetch!(owners, &1)) > 1)) |> MapSet.new()
  end

  defp assign_available_at(socket) do
    available_at = Catalog.refresh_available_at(socket.assigns.saved_snapshot)
    wait_ms = if available_at, do: DateTime.diff(available_at, DateTime.utc_now(), :millisecond)

    if socket.assigns.refresh_timer, do: Process.cancel_timer(socket.assigns.refresh_timer)

    if wait_ms && wait_ms > 0 do
      timer = Process.send_after(self(), :refresh_available, wait_ms)
      assign(socket, available_at: available_at, refresh_timer: timer)
    else
      assign(socket, available_at: nil, refresh_timer: nil)
    end
  end

  defp refresh_error(:missing_api_key), do: gettext("Frontpad API key is not set for this branch")

  defp refresh_error(:missing_settings),
    do: gettext("Frontpad API key is not set for this branch")

  defp refresh_error({:frontpad, error}), do: gettext("Frontpad error: %{error}", error: error)
  defp refresh_error(_reason), do: gettext("Frontpad did not respond, try again later")

  defp api_key?(crm), do: crm.frontpad && crm.frontpad.api_key not in [nil, ""]

  defp filter_products(products, ""), do: products

  defp filter_products(products, query) do
    query = String.downcase(String.trim(query))

    Enum.filter(products, fn product ->
      String.contains?(String.downcase(product["name"] || ""), query) or
        String.contains?(product["external_id"] || "", query)
    end)
  end

  defp seconds_left(available_at), do: max(DateTime.diff(available_at, DateTime.utc_now()), 0)

  defp countdown(seconds),
    do:
      "#{div(seconds, 60)}:#{seconds |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}"

  def staff_back_item(assigns) do
    path = ~p"/staff/b/#{assigns.current_branch}/integrations"
    if path, do: %{path: path, label: gettext("Back")}, else: false
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      subtitle={gettext("Products in Frontpad and their match with the app menu.")}
    >
      <:actions :if={@can_edit_branch and @tab == :settings}>
        <.button
          variant="primary"
          type="submit"
          form="frontpad-settings"
          phx-disable-with={gettext("Saving...")}
        >
          {gettext("Save")}
        </.button>
      </:actions>
      <:actions :if={api_key?(@crm)}>
        <.button
          :if={is_nil(@available_at)}
          variant="primary"
          id="frontpad-refresh"
          type="button"
          phx-click="refresh"
          phx-disable-with={gettext("Loading...")}
        >
          <.icon name="hero-arrow-path" class="size-4" /> {gettext("Get products")}
        </.button>
        <.button :if={@available_at} variant="outline" id="frontpad-refresh" type="button" disabled>
          <.icon name="hero-clock" class="size-4" />
          {gettext("Available in")}
          <span
            id="frontpad-countdown"
            phx-hook=".Countdown"
            data-until={DateTime.to_iso8601(@available_at)}
            class="tabular-nums"
          >
            {countdown(seconds_left(@available_at))}
          </span>
        </.button>
      </:actions>
    </.page_header>
    """
  end

  def staff_page_navigation(assigns) do
    ~H"""
    <DelivestWeb.Staff.SubsectionNavigation.integration_tabs active={@tab}>
      <:tab value={:settings} icon="hero-cog-6-tooth">
        {gettext("Settings")}
      </:tab>
      <:tab value={:check} icon="hero-check-badge">
        {gettext("Check")}
      </:tab>
      <:tab value={:products} icon="hero-cube">
        {gettext("Frontpad products")}
        <span :if={@snapshot}>({length(@snapshot.products)})</span>
      </:tab>
      <:tab value={:certificates} icon="hero-ticket">
        Сертификаты
      </:tab>
      <:tab value={:journal} icon="hero-queue-list">
        {gettext("Request journal")}
      </:tab>
    </DelivestWeb.Staff.SubsectionNavigation.integration_tabs>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Countdown">
        export default {
          mounted() {
            this.tick()
            this.timer = setInterval(() => this.tick(), 1000)
          },
          updated() {
            this.tick()
          },
          destroyed() {
            clearInterval(this.timer)
          },
          tick() {
            const left = Math.max(0, Math.round((Date.parse(this.el.dataset.until) - Date.now()) / 1000))
            this.el.textContent = `${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")}`
          }
        }
      </script>

      <section
        :if={@tab == :settings}
        id="frontpad-sending"
        class="rounded-box border border-base-300 bg-base-100 p-5"
      >
        <div class="flex flex-wrap items-center justify-between gap-4">
          <div>
            <h2 class="font-semibold">{gettext("Sending orders to Frontpad")}</h2>
            <p class="text-sm text-base-content/60">
              {cond do
                @availability.capabilities.orders -> gettext("Sending enabled")
                @availability.desired? -> gettext("Needs setup: choose order sources")
                true -> gettext("Sending disabled")
              end}
            </p>
          </div>
          <.button
            :if={@can_edit_branch}
            variant="primary"
            id="frontpad-toggle-sending"
            type="button"
            phx-click="toggle_sending"
          >
            {if(@crm.enabled and @active_provider == :frontpad,
              do: gettext("Disable sending"),
              else: gettext("Enable sending")
            )}
          </.button>
        </div>
      </section>

      <.live_component
        :if={@tab == :settings}
        module={HealthComponent}
        id="frontpad-health"
        provider={:frontpad}
        branch_id={@current_branch.id}
        staff={@current_staff}
        context={@context}
      />

      <section
        :if={@tab == :certificates}
        id="frontpad-certificates"
        class="rounded-box border border-base-300 bg-base-100 p-5 space-y-4"
      >
        <div>
          <h2 class="font-semibold">Проверка сертификата</h2>
          <p class="text-sm text-base-content/60">
            Frontpad проверяет только введённый номер. Список сертификатов через API недоступен.
          </p>
        </div>
        <form
          id="frontpad-certificate-form"
          phx-change="certificate_change"
          phx-submit="certificate_check"
          class="flex flex-wrap items-end gap-3"
        >
          <div class="min-w-56 flex-1">
            <.input
              id="frontpad-certificate-code"
              name="certificate[code]"
              label="Номер сертификата"
              value={@certificate_code}
              maxlength="20"
              autocomplete="off"
            />
          </div>
          <.button
            variant="primary"
            type="submit"
            phx-disable-with="Проверяем..."
          >Проверить</.button>
        </form>
        <p :if={@certificate_error} class="staff-alert staff-alert-error">{@certificate_error}</p>
        <div
          :if={@certificate_result}
          id="frontpad-certificate-result"
          class="staff-alert staff-alert-success"
        >
          <span>{certificate_result_label(@certificate_result)}</span>
        </div>
      </section>

      <Setup.guide :if={@tab == :settings} crm={@crm} branch={@current_branch} />

      <Setup.settings_form
        :if={@tab == :settings}
        form={@form}
        crm={@crm}
        active_provider={@active_provider}
        can_edit={@can_edit_branch}
      />

      <StopRefresh.stop_sync_panel
        :if={@tab == :settings and @crm.frontpad.sync_stops}
        result={@stop_sync}
        state={@stop_refresh}
        can_edit={@can_edit_branch}
      />

      <div
        :if={@tab in [:check, :products] and !api_key?(@crm)}
        id="frontpad-not-configured"
        class="staff-alert"
      >
        <.icon name="hero-information-circle" class="size-5" />
        <span>{gettext("Frontpad API key is not set for this branch")}</span>
        <.button
          variant="outline"
          type="button"
          class="staff-button-sm"
          phx-click="tab"
          phx-value-tab="settings"
        >
          {gettext("Settings")}
        </.button>
      </div>

      <.live_component
        :if={@tab == :journal}
        module={JournalComponent}
        id="frontpad-journal"
        provider={:frontpad}
        branch_id={@current_branch.id}
      />

      <%= if @tab in [:check, :products] and api_key?(@crm) do %>
        <%= if @snapshot do %>
          <p class="text-sm text-base-content/60">
            {gettext("Received from Frontpad")}: {Formatters.local_datetime(@snapshot.checked_at)}
          </p>

          <CatalogComponents.check_results
            :if={@tab == :check}
            issues={@issues}
            branch={@current_branch}
            can_accept_price={@can_accept_price}
            accepting_price={@accepting_price}
            shared_products={@shared_products}
          />
          <CatalogComponents.crm_products
            :if={@tab == :products}
            products={filter_products(@snapshot.products, @query)}
            query={@query}
          />
        <% else %>
          <.empty_state
            id="frontpad-empty"
            class="py-10"
            title={
              gettext(
                "Products have not been received yet. Get them from Frontpad to check the menu."
              )
            }
          />
        <% end %>
      <% end %>
    </div>
    """
  end

  defp certificate_error({:frontpad, "invalid_certificate"}),
    do: "Сертификат не найден или недействителен"

  defp certificate_error({:throttled, _}),
    do: "Слишком частые запросы. Повторите через несколько секунд"

  defp certificate_error(:invalid_code), do: "Укажите номер сертификата (не более 20 символов)"
  defp certificate_error(:inactive_provider), do: "Frontpad не подключён к заказам сайта"
  defp certificate_error(:not_configured), do: "Ключ Frontpad не настроен"
  defp certificate_error(:forbidden), do: "Недостаточно прав для проверки сертификата"
  defp certificate_error(_), do: "Не удалось проверить сертификат во Frontpad"

  defp certificate_result_label(%{"type" => "percent", "sale" => sale}),
    do: "Скидка #{sale}%"

  defp certificate_result_label(%{"type" => "amount", "amount" => amount}),
    do: "Скидка #{Delivest.Money.format(amount)}"

  defp certificate_result_label(%{"type" => "product", "name" => name, "price" => price}),
    do: "Товар: #{name}, цена #{Delivest.Money.format(price)}"
end
