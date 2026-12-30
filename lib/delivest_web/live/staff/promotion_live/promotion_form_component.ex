defmodule DelivestWeb.Staff.PromotionLive.PromotionFormComponent do
  use DelivestWeb, :live_component

  alias Delivest.{Net, Promo}
  alias Delivest.Integrations.{Crm, Frontpad}
  alias Delivest.Integrations.Crm.Certificates
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.StaffAccess
  alias Delivest.Promo.{CertificateReward, Dsl}
  alias DelivestWeb.Staff.OrderLive.OrderHelpers
  alias Phoenix.LiveView.JS

  alias DelivestWeb.Staff.PromotionLive.{
    PromotionHelpers,
    RulesBuilder,
    RulesHelp,
    RulesText
  }

  def update(%{picker_result: %{ids: ids}}, socket) do
    %{kind: kind, index: index} = socket.assigns.picker_target
    allowed = Map.new(socket.assigns.picker_products, &{&1.id, &1.slug})
    slugs = ids |> Enum.map(&Map.get(allowed, &1)) |> Enum.reject(&is_nil/1)

    rows =
      if kind == :condition,
        do: socket.assigns.builder.conditions,
        else: socket.assigns.builder.effects

    rows =
      List.update_at(rows, index, fn row ->
        if Map.has_key?(row, "product"),
          do: Map.put(row, "product", List.first(slugs) || ""),
          else: Map.put(row, "products", slugs)
      end)

    builder =
      if kind == :condition,
        do: %{socket.assigns.builder | conditions: rows},
        else: %{socket.assigns.builder | effects: rows}

    {:ok, socket |> assign(builder: builder, picker_target: nil) |> refresh(form_action(socket))}
  end

  def update(%{picker_cancelled: true}, socket), do: {:ok, assign(socket, picker_target: nil)}

  @impl true
  def update(assigns, socket) do
    context =
      {assigns.promotion.id, assigns.branch_id, assigns.promotion.kind, assigns.template,
       assigns.action}

    socket = assign(socket, assigns)

    if socket.assigns[:form] && socket.assigns[:loaded_context] == context do
      {:ok, socket}
    else
      {mode, builder} =
        if assigns.template in ~w(gift_threshold bundle pickup),
          do: {:builder, RulesBuilder.template(assigns.template)},
          else: initial_builder(assigns.promotion.rules)

      certificate = assigns.promotion.crm_certificate
      picker_products = Net.list_branch_products(assigns.branch_id, preload: :category)

      {:ok,
       socket
       |> assign(
         loaded_context: context,
         products: Enum.map(picker_products, &{&1.name, &1.slug}),
         picker_products: picker_products,
         picker_target: nil,
         mode: mode,
         builder: builder,
         params: %{},
         show_errors: false,
         mode_error: false,
         certificate_available: certificate_available?(assigns.branch_id),
         reward_mode: if(certificate, do: :certificate, else: :manual),
         manual_effects: if(certificate, do: [], else: builder.effects),
         certificate_code: (certificate || %{})["code"] || "",
         certificate_original: certificate,
         certificate_legacy_unchanged: certificate != nil,
         certificate_result: certificate,
         certificate_token: nil,
         certificate_error: nil
       )
       |> refresh(nil)}
    end
  end

  @impl true
  def handle_event("validate", %{"promotion" => params} = all, socket) do
    {:noreply, socket |> take_params(params, all) |> refresh(:validate)}
  end

  def handle_event("save", %{"promotion" => params} = all, socket) do
    socket = socket |> take_params(params, all) |> assign(show_errors: true) |> refresh(:insert)

    if certificate_save_token(socket.assigns) == :unverified do
      {:noreply, assign(socket, certificate_error: "Сначала проверьте номер сертификата")}
    else
      if builder_errors(socket.assigns) == %{} do
        case save(
               socket.assigns,
               full_params(socket.assigns)
               |> Map.put("crm_certificate_token", certificate_save_token(socket.assigns))
             ) do
          {:ok, promotion} ->
            send(self(), {__MODULE__, {:saved, promotion}})
            {:noreply, push_event(socket, "staff:form-saved", %{id: "promotion-form"})}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, socket |> assign(show_errors: true) |> assign_form(changeset)}

          {:error, :forbidden} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               gettext("You don't have permission to perform this action.")
             )}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, gettext("Failed to save promotion"))}
        end
      else
        {:noreply, socket |> assign(show_errors: true) |> refresh(:insert)}
      end
    end
  end

  def handle_event("check_certificate", _params, socket) do
    code = String.trim(socket.assigns.certificate_code)

    if socket.assigns.reward_mode != :certificate or not socket.assigns.certificate_available or
         String.length(code) not in 4..20 do
      {:noreply,
       assign(socket,
         certificate_result: nil,
         certificate_token: nil,
         certificate_legacy_unchanged: false,
         certificate_error: "Укажите номер сертификата (от 4 до 20 символов)"
       )}
    else
      case Certificates.verify(
             socket.assigns.current_staff,
             socket.assigns.branch_id,
             "frontpad",
             code,
             if(socket.assigns.action == :new, do: "promotions.create", else: "promotions.update")
           ) do
        {:ok, snapshot, token} ->
          case CertificateReward.effect(snapshot, socket.assigns.branch_id) do
            {:ok, effect} ->
              builder = %{socket.assigns.builder | effects: [RulesBuilder.effect_row(effect)]}

              {:noreply,
               socket
               |> assign(
                 builder: builder,
                 certificate_code: code,
                 certificate_result: snapshot,
                 certificate_token: token,
                 certificate_legacy_unchanged: false,
                 certificate_error: nil
               )
               |> refresh(form_action(socket))}

            {:error, reason} ->
              {:noreply,
               assign(socket,
                 certificate_result: nil,
                 certificate_token: nil,
                 certificate_legacy_unchanged: false,
                 certificate_error: certificate_error(reason)
               )}
          end

        {:error, reason} ->
          {:noreply,
           assign(socket,
             certificate_result: nil,
             certificate_token: nil,
             certificate_legacy_unchanged: false,
             certificate_error: certificate_error(reason)
           )}
      end
    end
  end

  def handle_event("reward_mode", %{"mode" => mode}, socket)
      when mode in ~w(manual certificate) do
    if mode == to_string(socket.assigns.reward_mode) or
         (mode == "certificate" and not socket.assigns.certificate_available) do
      {:noreply, socket}
    else
      manual_effects =
        if mode == "certificate",
          do: socket.assigns.builder.effects,
          else: socket.assigns.manual_effects

      builder = %{
        socket.assigns.builder
        | effects: if(mode == "certificate", do: [], else: manual_effects)
      }

      {:noreply,
       socket
       |> assign(
         reward_mode: String.to_existing_atom(mode),
         manual_effects: manual_effects,
         builder: builder,
         certificate_code: "",
         certificate_result: nil,
         certificate_token: nil,
         certificate_legacy_unchanged: false,
         certificate_error: nil
       )
       |> refresh(form_action(socket))}
    end
  end

  def handle_event("add_condition", %{"type" => type}, socket),
    do: update_builder(socket, &RulesBuilder.add_condition(&1, type))

  def handle_event("template", %{"type" => type}, socket) when type in ~w(discount first_order),
    do: update_builder(socket, fn _builder -> RulesBuilder.template(type) end)

  def handle_event("remove_condition", %{"index" => index}, socket),
    do: update_builder(socket, &RulesBuilder.remove_condition(&1, String.to_integer(index)))

  def handle_event("add_effect", %{"type" => type}, socket),
    do: update_effect_builder(socket, &RulesBuilder.add_effect(&1, type))

  def handle_event("remove_effect", %{"index" => index}, socket),
    do: update_effect_builder(socket, &RulesBuilder.remove_effect(&1, String.to_integer(index)))

  def handle_event("remove_product", %{"index" => index, "slug" => slug} = params, socket),
    do:
      update_builder(
        socket,
        &RulesBuilder.remove_product(&1, String.to_integer(index), slug, params["kind"])
      )

  def handle_event("open_product_picker", %{"kind" => kind, "index" => index}, socket)
      when kind in ~w(condition effect) do
    index = String.to_integer(index)

    rows =
      if kind == "condition",
        do: socket.assigns.builder.conditions,
        else: socket.assigns.builder.effects

    case Enum.at(rows, index) do
      %{} = row ->
        target = %{
          kind: String.to_existing_atom(kind),
          index: index,
          slugs: List.wrap(row["products"] || row["product"])
        }

        {:noreply, assign(socket, picker_target: target)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("builder_mode", _params, socket) do
    rules = Ecto.Changeset.get_field(socket.assigns.form.source, :rules)

    case RulesBuilder.from_rules(rules) do
      {:ok, builder} ->
        {:noreply,
         socket
         |> assign(mode: :builder, builder: builder, mode_error: false)
         |> refresh(form_action(socket))}

      :error ->
        {:noreply, assign(socket, mode_error: true)}
    end
  end

  def handle_event("text_mode", _params, socket), do: {:noreply, socket}

  defp take_params(socket, params, all) do
    params = Map.merge(Map.take(socket.assigns.params, ["code"]), params)
    socket = assign(socket, params: params)
    certificate = Map.get(all, "certificate", %{})
    certificate = if is_map(certificate), do: certificate, else: %{}
    code = Map.get(certificate, "code", socket.assigns.certificate_code)
    code = if is_binary(code), do: String.trim(code), else: ""

    socket =
      cond do
        socket.assigns.action == :new and params["kind"] in ["personal_code", "automatic"] ->
          assign(socket,
            reward_mode: :manual,
            certificate_code: "",
            certificate_result: nil,
            certificate_token: nil,
            certificate_legacy_unchanged: false,
            certificate_error: nil
          )

        code == socket.assigns.certificate_code ->
          socket

        true ->
          assign(socket,
            certificate_code: code,
            certificate_result: nil,
            certificate_token: nil,
            certificate_legacy_unchanged: false,
            certificate_error: nil
          )
      end

    if socket.assigns.mode == :builder do
      builder = RulesBuilder.from_params(Map.get(all, "builder", %{}))

      builder =
        if socket.assigns.reward_mode == :certificate,
          do: %{builder | effects: socket.assigns.builder.effects},
          else: builder

      assign(socket, builder: builder)
    else
      socket
    end
  end

  defp update_builder(socket, fun) do
    {:noreply,
     socket |> assign(builder: fun.(socket.assigns.builder)) |> refresh(form_action(socket))}
  end

  defp update_effect_builder(%{assigns: %{reward_mode: :certificate}} = socket, _fun),
    do: {:noreply, socket}

  defp update_effect_builder(socket, fun), do: update_builder(socket, fun)

  defp form_action(socket), do: socket.assigns.form.source.action

  defp refresh(socket, action) do
    changeset =
      socket.assigns.promotion
      |> Promo.change_promotion(full_params(socket.assigns))
      |> Map.put(:action, action)

    changeset =
      if action == :validate and not socket.assigns.show_errors do
        %{
          changeset
          | errors:
              Enum.filter(changeset.errors, fn {key, _} ->
                Map.has_key?(socket.assigns.params, to_string(key)) and
                  not Map.has_key?(socket.assigns.params, "_unused_#{key}")
              end)
        }
      else
        changeset
      end

    assign_form(socket, changeset)
  end

  defp full_params(%{mode: :builder, builder: builder} = assigns),
    do:
      assigns.params
      |> Map.put("rules", RulesBuilder.to_rules(builder))
      |> put_kind(assigns)
      |> PromotionHelpers.window_to_utc()

  defp full_params(assigns),
    do: assigns.params |> put_kind(assigns) |> PromotionHelpers.window_to_utc()

  defp put_kind(params, %{action: :edit, promotion: promotion}),
    do: Map.put(params, "kind", to_string(promotion.kind))

  defp put_kind(params, %{promotion: promotion}),
    do:
      Map.put(
        params,
        "kind",
        if(params["kind"] in ~w(public_code personal_code automatic),
          do: params["kind"],
          else: to_string(promotion.kind)
        )
      )

  defp builder_errors(%{mode: :builder, builder: builder, template: "bundle"}) do
    errors = RulesBuilder.errors(builder)

    {_, duplicate} =
      builder.conditions
      |> Enum.with_index()
      |> Enum.reduce({MapSet.new(), nil}, fn
        {%{"type" => "has", "product" => product}, index}, {seen, duplicate}
        when is_binary(product) and product != "" ->
          if MapSet.member?(seen, product),
            do: {seen, duplicate || index},
            else: {MapSet.put(seen, product), duplicate}

        _, state ->
          state
      end)

    if duplicate,
      do: Map.put(errors, {:condition, duplicate}, "Выберите другой товар для набора"),
      else: errors
  end

  defp builder_errors(%{mode: :builder, builder: builder}), do: RulesBuilder.errors(builder)
  defp builder_errors(_assigns), do: %{}

  defp save(%{action: :new} = assigns, params),
    do:
      Promo.create_promotion(
        Delivest.Identity.fresh_staff(assigns.current_staff),
        assigns.branch_id,
        params
      )

  defp save(assigns, params),
    do:
      Promo.update_promotion(
        Delivest.Identity.fresh_staff(assigns.current_staff),
        assigns.promotion,
        params
      )

  defp initial_builder(nil), do: {:builder, RulesBuilder.new()}

  defp initial_builder(rules) do
    case RulesBuilder.from_rules(rules) do
      {:ok, builder} -> {:builder, builder}
      :error -> {:text, RulesBuilder.new()}
    end
  end

  defp assign_form(socket, changeset) do
    rules = Ecto.Changeset.get_field(changeset, :rules)

    assign(socket,
      form: to_form(changeset),
      rules: rules,
      preview: preview(rules, socket.assigns.products)
    )
  end

  defp preview(rules, products) do
    case Dsl.parse(rules) do
      {:ok, strategy} ->
        RulesText.describe(strategy, Map.new(products, fn {name, slug} -> {slug, name} end))

      {:error, _errors} ->
        nil
    end
  end

  defp picker_single?(builder, %{kind: kind, index: index}) do
    rows = if kind == :condition, do: builder.conditions, else: builder.effects
    rows |> Enum.at(index, %{}) |> Map.has_key?("product")
  end

  defp rules_placeholder, do: "when subtotal >= 1500\nthen discount 10%"

  defp template_hint("gift_threshold"),
    do: "Укажите минимальную сумму, подарок и количество."

  defp template_hint("bundle"),
    do: "Выберите два разных товара и укажите скидку на заказ."

  defp template_hint("pickup"),
    do: "Укажите награду для самовывоза."

  defp condition_label("subtotal"), do: gettext("Cart total")
  defp condition_label("quantity"), do: gettext("Number of items")
  defp condition_label("has_any"), do: gettext("N products from a list")
  defp condition_label("has"), do: gettext("Product in cart")
  defp condition_label("fulfillment"), do: gettext("Fulfillment method")
  defp condition_label("time"), do: gettext("Time of day")
  defp condition_label("weekday"), do: gettext("Days of week")
  defp condition_label("order_channel"), do: "Канал заказа"
  defp condition_label("first_order"), do: gettext("First website order")

  defp condition_icon("subtotal"), do: "hero-banknotes"
  defp condition_icon("quantity"), do: "hero-square-3-stack-3d"
  defp condition_icon("has_any"), do: "hero-shopping-bag"
  defp condition_icon("has"), do: "hero-shopping-bag"
  defp condition_icon("fulfillment"), do: "hero-truck"
  defp condition_icon("time"), do: "hero-clock"
  defp condition_icon("weekday"), do: "hero-calendar-days"
  defp condition_icon("order_channel"), do: "hero-device-phone-mobile"
  defp condition_icon("first_order"), do: "hero-sparkles"

  defp effect_label("percent"), do: gettext("Percentage discount")
  defp effect_label("amount"), do: gettext("Fixed discount")
  defp effect_label("gift_any"), do: gettext("Gift choice")
  defp effect_label("gift"), do: gettext("Gift product")
  defp effect_label("price"), do: gettext("Special price")

  defp effect_icon("percent"), do: "hero-receipt-percent"
  defp effect_icon("amount"), do: "hero-banknotes"
  defp effect_icon("gift_any"), do: "hero-gift"
  defp effect_icon("gift"), do: "hero-gift"
  defp effect_icon("price"), do: "hero-tag"

  defp op_options do
    [
      {gettext("at least"), ">="},
      {gettext("more than"), ">"},
      {gettext("at most"), "<="},
      {gettext("less than"), "<"},
      {gettext("exactly"), "="}
    ]
  end

  defp weekday_label("mon"), do: gettext("Mon")
  defp weekday_label("tue"), do: gettext("Tue")
  defp weekday_label("wed"), do: gettext("Wed")
  defp weekday_label("thu"), do: gettext("Thu")
  defp weekday_label("fri"), do: gettext("Fri")
  defp weekday_label("sat"), do: gettext("Sat")
  defp weekday_label("sun"), do: gettext("Sun")

  defp product_name(products, slug) do
    Enum.find_value(products, slug, fn {name, product_slug} -> product_slug == slug && name end)
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, errors: builder_errors(assigns))

    ~H"""
    <div>
      <.form
        for={@form}
        id="promotion-form"
        phx-target={@myself}
        phx-change="validate"
        data-staff-dirty
        phx-submit="save"
        class="grid gap-6 lg:grid-cols-[minmax(0,1fr)_22rem] items-start"
      >
        <div class="space-y-4 min-w-0">
          <.step number={1} title={gettext("Basics")}>
            <p class="text-sm text-base-content/70">{gettext("How should it apply?")}</p>
            <div
              id="promotion-kind"
              class="grid gap-2 sm:grid-cols-3"
            >
              <label
                :for={kind <- PromotionHelpers.kinds()}
                class={[
                  "rounded-box border p-3 flex flex-col gap-1 transition-colors",
                  to_string(@form[:kind].value) == to_string(kind) &&
                    "border-primary bg-primary/5 ring-1 ring-primary",
                  to_string(@form[:kind].value) != to_string(kind) && "border-base-300",
                  @action == :new && "cursor-pointer hover:border-primary/60",
                  @action != :new && to_string(@form[:kind].value) != to_string(kind) &&
                    "opacity-40"
                ]}
              >
                <input
                  type="radio"
                  class="hidden"
                  name={@form[:kind].name}
                  value={kind}
                  checked={to_string(@form[:kind].value) == to_string(kind)}
                  disabled={@action != :new}
                />
                <span class="flex items-center gap-2 font-bold text-sm">
                  <.icon name={PromotionHelpers.kind_icon(kind)} class="size-4 text-primary" />
                  {PromotionHelpers.kind_label(kind)}
                </span>
                <span class="text-xs text-base-content/60">
                  {PromotionHelpers.kind_hint(kind)}
                </span>
              </label>
            </div>

            <div class="grid gap-x-4 sm:grid-cols-2">
              <.input field={@form[:name]} type="text" label={gettext("Name")} maxlength="100" />
              <div :if={to_string(@form[:kind].value) == "public_code"}>
                <.input
                  field={@form[:code]}
                  type="text"
                  label={gettext("Promo code")}
                  placeholder="SUMMER2026"
                  maxlength="32"
                  class="staff-input w-full font-mono uppercase"
                />
              </div>
            </div>

            <.input
              field={@form[:description]}
              type="textarea"
              rows="2"
              label={gettext("Description for customers")}
              maxlength="500"
            />

            <p
              :if={to_string(@form[:kind].value) == "personal_code"}
              class="text-xs text-base-content/60"
            >
              {gettext(
                "Unique codes are issued to clients from the promotion list or the client page."
              )}
            </p>
          </.step>

          <%= if @mode == :builder do %>
            <p :if={@template} id="promotion-template-hint" class="text-sm text-base-content/70">
              {template_hint(@template)}
            </p>
            <.step
              number={2}
              title={gettext("When does it apply?")}
            >
              <div
                :if={length(@builder.conditions) > 1}
                class="grid grid-cols-[auto_minmax(0,1fr)] items-center gap-2 text-sm [&>fieldset]:m-0 [&>fieldset]:p-0"
              >
                <label for="builder-match">{gettext("Apply when")}</label>
                <.input
                  type="select"
                  name="builder[match]"
                  class="staff-select-sm max-w-max"
                  id="builder-match"
                  options={[
                    {gettext("all conditions are met"), "all"},
                    {gettext("any condition is met"), "any"}
                  ]}
                  value={@builder.match}
                />
              </div>
              <input
                :if={length(@builder.conditions) <= 1}
                type="hidden"
                name="builder[match]"
                value={@builder.match}
              />

              <p :if={@builder.conditions == []} class="text-sm text-base-content/60">
                Без условий награда действует для всех заказов. Добавьте условие, если нужно ограничение.
              </p>
              <div id="builder-conditions" class="grid gap-2 xl:grid-cols-2">
                <.condition_panel
                  rows={@builder.conditions}
                  match={@builder.match}
                  errors={@errors}
                  show_errors={@show_errors}
                  products={@products}
                  target={@myself}
                />
              </div>

              <.add_buttons
                types={RulesBuilder.condition_types()}
                label={&condition_label/1}
                icon={&condition_icon/1}
                event="add_condition"
                target={@myself}
                id="add-condition"
              />
            </.step>

            <.step
              number={3}
              title={gettext("What does the customer get?")}
            >
              <div
                :if={
                  (@certificate_available || @certificate_original) &&
                    to_string(@form[:kind].value) == "public_code"
                }
                id="promotion-reward-mode"
                class="grid grid-cols-2 gap-2 mb-4"
              >
                <.button
                  type="button"
                  id="promotion-manual-reward"
                  variant={if(@reward_mode == :manual, do: "primary", else: "outline")}
                  class="staff-button-sm"
                  phx-click="reward_mode"
                  phx-value-mode="manual"
                  phx-target={@myself}
                >
                  Награда сайта
                </.button>
                <.button
                  type="button"
                  id="promotion-certificate-reward"
                  variant={if(@reward_mode == :certificate, do: "primary", else: "outline")}
                  class="staff-button-sm"
                  phx-click="reward_mode"
                  phx-value-mode="certificate"
                  phx-target={@myself}
                  disabled={!@certificate_available}
                >
                  Сертификат Frontpad
                </.button>
              </div>
              <div
                :if={@reward_mode == :manual}
                id="builder-effects"
                class="grid gap-2 xl:grid-cols-2"
              >
                <.reward_panel
                  rows={@builder.effects}
                  match={@builder.match}
                  errors={@errors}
                  show_errors={@show_errors}
                  products={@products}
                  target={@myself}
                />
              </div>

              <p
                :if={@reward_mode == :manual && @builder.effects == []}
                id="promotion-reward-error"
                class={[
                  "rounded-box border border-dashed p-3 text-sm",
                  @show_errors && "border-error text-error",
                  !@show_errors && "border-base-300 text-base-content/60"
                ]}
              >
                {if @show_errors,
                  do: "Добавьте награду перед сохранением.",
                  else: "Выберите, что получит клиент."}
              </p>

              <.add_buttons
                :if={@reward_mode == :manual}
                types={RulesBuilder.effect_types()}
                label={&effect_label/1}
                icon={&effect_icon/1}
                event="add_effect"
                target={@myself}
                id="add-effect"
              />
              <div
                :if={@reward_mode == :certificate}
                id="promotion-crm-certificate"
                class="rounded-box border border-base-300 p-4 space-y-3"
              >
                <p class="text-xs text-base-content/60">
                  Укажите номер и нажмите «Проверить». Frontpad сообщит награду. Срок и лимиты использования он не передаёт.
                </p>
                <.input
                  id="promotion-certificate-code"
                  name="certificate[code]"
                  label="Номер сертификата"
                  value={@certificate_code}
                  minlength="4"
                  maxlength="20"
                  autocomplete="off"
                />
                <.button
                  variant="outline"
                  type="button"
                  class="staff-button-sm"
                  phx-click="check_certificate"
                  phx-target={@myself}
                  disabled={!@certificate_available}
                >
                  Проверить
                </.button>
                <p :if={@certificate_error} class="text-sm text-error">{@certificate_error}</p>
                <div
                  :if={@certificate_result}
                  id="promotion-certificate-result"
                  class="text-sm text-success font-medium"
                >
                  {certificate_label(@certificate_result)}
                  <p
                    :if={@certificate_legacy_unchanged && @certificate_original["reward"] != true}
                    class="text-warning"
                  >
                    Сохранены прежние правила сайта. Повторная проверка заменит награду условиями Frontpad.
                  </p>
                </div>
              </div>
            </.step>
          <% else %>
            <.step number={2} title={gettext("Rules")}>
              <.input
                field={@form[:rules]}
                type="textarea"
                rows="10"
                class="staff-textarea w-full font-mono text-sm"
                spellcheck="false"
                placeholder={rules_placeholder()}
              />

              <RulesHelp.render_help />

              <div class="flex flex-wrap items-center gap-2">
                <.button
                  variant="outline"
                  type="button"
                  class="staff-button-sm"
                  phx-click="builder_mode"
                  phx-target={@myself}
                >
                  <.icon name="hero-adjustments-horizontal" class="size-4" />
                  {gettext("Back to the constructor")}
                </.button>
                <span :if={@mode_error} class="text-xs text-warning">
                  {gettext("These rules are too complex for the constructor.")}
                </span>
              </div>
            </.step>
          <% end %>
        </div>

        <aside class="space-y-4 lg:sticky lg:top-4">
          <.step title={gettext("Summary")}>
            <.rules_preview preview={@preview} />
            <p :if={!@preview} class="text-sm text-base-content/60">
              {gettext("Add a reward to see what the customer gets.")}
            </p>
          </.step>

          <.step
            title={gettext("Limits")}
            hint={gettext("Leave empty for no limit. Per-client limits need the client's phone.")}
          >
            <.input
              field={@form[:starts_at]}
              type="datetime-local"
              label={gettext("Starts")}
              value={PromotionHelpers.local_input(@form[:starts_at].value)}
            />
            <.input
              field={@form[:ends_at]}
              type="datetime-local"
              label={gettext("Ends")}
              value={PromotionHelpers.local_input(@form[:ends_at].value)}
            />
            <div class="grid grid-cols-2 gap-x-3">
              <.input
                field={@form[:usage_limit]}
                type="number"
                min="1"
                label={gettext("Total uses")}
              />
              <.input
                field={@form[:per_client_limit]}
                type="number"
                min="1"
                label={gettext("Uses per client")}
              />
            </div>
          </.step>

          <.step
            title={gettext("Compatibility")}
            hint={
              gettext(
                "An entered promo code always goes first. Automatic promotions follow by priority; a non-combinable one blocks the rest."
              )
            }
          >
            <.input field={@form[:priority]} type="number" label={gettext("Priority")} />
            <.input
              :if={
                @reward_mode == :manual or
                  (@certificate_legacy_unchanged and @certificate_original["reward"] != true)
              }
              field={@form[:combinable]}
              type="checkbox"
              label={gettext("Combines with other combinable promotions")}
            />
            <.input field={@form[:enabled]} type="checkbox" label={gettext("Enabled")} />
          </.step>

          <div class="flex gap-3">
            <.button variant="outline" patch={@patch} class="flex-1">{gettext("Cancel")}</.button>
          </div>
        </aside>
      </.form>
      <.live_component
        :if={@picker_target}
        module={DelivestWeb.Staff.ProductLive.ProductPicker}
        id="promotion-product-picker"
        products={@picker_products}
        selected_ids={
          for product <- @picker_products, product.slug in @picker_target.slugs, do: product.id
        }
        title={gettext("Which products?")}
        mode={if picker_single?(@builder, @picker_target), do: :single, else: :multiple}
        on_save={fn ids -> send_update(__MODULE__, id: @id, picker_result: %{ids: ids}) end}
        on_cancel={fn -> send_update(__MODULE__, id: @id, picker_cancelled: true) end}
      />
    </div>
    """
  end

  attr :rows, :list, required: true
  attr :match, :string, required: true
  attr :errors, :map, required: true
  attr :show_errors, :boolean, required: true
  attr :products, :list, required: true
  attr :target, :any, required: true

  defp condition_panel(assigns) do
    ~H"""
    <.rule_rows
      kind={:condition}
      rows={@rows}
      match={@match}
      errors={@errors}
      show_errors={@show_errors}
      products={@products}
      target={@target}
    />
    """
  end

  attr :rows, :list, required: true
  attr :match, :string, required: true
  attr :errors, :map, required: true
  attr :show_errors, :boolean, required: true
  attr :products, :list, required: true
  attr :target, :any, required: true

  defp reward_panel(assigns) do
    ~H"""
    <.rule_rows
      kind={:effect}
      rows={@rows}
      match={@match}
      errors={@errors}
      show_errors={@show_errors}
      products={@products}
      target={@target}
    />
    """
  end

  attr :kind, :atom, required: true
  attr :rows, :list, required: true
  attr :match, :string, required: true
  attr :errors, :map, required: true
  attr :show_errors, :boolean, required: true
  attr :products, :list, required: true
  attr :target, :any, required: true

  defp rule_rows(assigns) do
    ~H"""
    <.rule_card
      :for={{row, index} <- Enum.with_index(@rows)}
      id={"#{@kind}-#{index}"}
      icon={if @kind == :condition, do: condition_icon(row["type"]), else: effect_icon(row["type"])}
      title={
        if @kind == :condition, do: condition_label(row["type"]), else: effect_label(row["type"])
      }
      error={@show_errors && Map.get(@errors, {@kind, index})}
      remove={if @kind == :condition, do: "remove_condition", else: "remove_effect"}
      index={index}
      target={@target}
    >
      <:connector :if={@kind == :condition && index > 0}>
        {if @match == "any", do: gettext("or"), else: gettext("and")}
      </:connector>
      <input
        type="hidden"
        name={"builder[#{if @kind == :condition, do: "conditions", else: "effects"}][#{index}][type]"}
        value={row["type"]}
      />
      <.condition_fields
        :if={@kind == :condition}
        row={row}
        index={index}
        products={@products}
        target={@target}
      />
      <.effect_fields
        :if={@kind == :effect}
        row={row}
        index={index}
        products={@products}
        target={@target}
      />
    </.rule_card>
    """
  end

  attr :number, :integer, default: nil
  attr :title, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  defp step(assigns) do
    ~H"""
    <section class="rounded-box border border-base-300 bg-base-100 p-4 sm:p-5 space-y-3">
      <div class="flex items-center gap-2">
        <span
          :if={@number}
          class="size-6 rounded-full bg-primary text-primary-content text-xs font-bold flex items-center justify-center shrink-0"
        >
          {@number}
        </span>
        <h3 class="font-bold">{@title}</h3>
      </div>
      <p :if={@hint} class="text-xs text-base-content/60">{@hint}</p>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :error, :any, default: nil
  attr :remove, :string, required: true
  attr :index, :integer, required: true
  attr :target, :any, required: true
  slot :connector
  slot :inner_block, required: true

  defp rule_card(assigns) do
    ~H"""
    <div id={@id}>
      <div
        :if={@connector != []}
        class="text-center text-xs font-bold uppercase text-base-content/50 -mt-1 mb-1"
      >
        {render_slot(@connector)}
      </div>
      <div class={[
        "rounded-box border p-3 space-y-2 bg-base-100",
        if(@error, do: "border-error", else: "border-base-300")
      ]}>
        <div class="flex items-center gap-2">
          <.icon name={@icon} class="size-4 text-primary" />
          <span class="text-sm font-bold flex-1">{@title}</span>
          <.button
            variant="icon"
            type="button"
            class="staff-button-xs text-base-content/50 hover:text-error"
            phx-click={@remove}
            phx-value-index={@index}
            phx-target={@target}
            title={gettext("Remove")}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </.button>
        </div>
        {render_slot(@inner_block)}
        <p :if={@error} class="text-xs text-error">{@error}</p>
      </div>
    </div>
    """
  end

  attr :types, :list, required: true
  attr :label, :any, required: true
  attr :icon, :any, required: true
  attr :event, :string, required: true
  attr :target, :any, required: true
  attr :id, :string, required: true

  defp add_buttons(assigns) do
    ~H"""
    <details id={@id} class="group">
      <%!-- admin-ui-guard: specialized native details disclosure keeps summary semantics. --%>
      <summary class="staff-button staff-button-sm staff-button-primary cursor-pointer list-none">
        <.icon name="hero-plus" class="size-4" />
        {if @event == "add_effect", do: "Добавить награду", else: "Добавить условие"}
      </summary>
      <div class="flex flex-wrap gap-1.5 pt-3">
        <.button
          :for={type <- @types}
          type="button"
          variant="primary"
          class="staff-button-xs"
          phx-click={@event}
          phx-value-type={type}
          phx-target={@target}
        >
          <.icon name={@icon.(type)} class="size-3.5" />
          {@label.(type)}
        </.button>
      </div>
    </details>
    """
  end

  attr :preview, :map, default: nil

  defp rules_preview(assigns) do
    ~H"""
    <div
      :if={@preview}
      id="rules-preview"
      class="rounded-box border border-success/30 bg-success/5 p-3 text-sm space-y-1"
    >
      <p :if={@preview.condition}>
        <span class="font-bold">{gettext("When")}:</span> {@preview.condition}
      </p>
      <p :if={!@preview.condition} class="text-base-content/60">{gettext("Always")}</p>
      <p>
        <span class="font-bold">{gettext("Then")}:</span> {Enum.join(@preview.effects, "; ")}
      </p>
    </div>
    """
  end

  attr :row, :map, required: true
  attr :index, :integer, required: true
  attr :products, :list, required: true

  attr :target, :any, required: true

  defp condition_fields(%{row: %{"type" => type}} = assigns) when type in ~w(subtotal quantity) do
    ~H"""
    <div class="grid grid-cols-[minmax(0,9rem)_minmax(0,1fr)_auto] items-center gap-2 [&>fieldset]:m-0 [&>fieldset]:p-0">
      <.input
        type="select"
        name={"builder[conditions][#{@index}][op]"}
        class="staff-select-sm"
        id={"builder-c#{@index}-op"}
        aria-label={gettext("Comparison")}
        options={op_options()}
        value={@row["op"]}
      />
      <.input
        type={if @row["type"] == "subtotal", do: "text", else: "number"}
        {%{inputmode: if(@row["type"] == "subtotal", do: "decimal", else: "numeric")}}
        class="staff-input staff-input-sm"
        min="0"
        name={"builder[conditions][#{@index}][value]"}
        value={@row["value"]}
        id={"builder-c#{@index}-value"}
        aria-label={condition_label(@row["type"])}
        aria-describedby={"builder-c#{@index}-unit"}
        placeholder={if @row["type"] == "subtotal", do: "1500", else: "3"}
      />
      <span id={"builder-c#{@index}-unit"} class="text-sm text-base-content/50">
        {if @row["type"] == "subtotal", do: "₽", else: gettext("pcs")}
      </span>
    </div>
    """
  end

  defp condition_fields(%{row: %{"type" => "has_any"}} = assigns) do
    ~H"""
    <.list_and_count row={@row} index={@index} products={@products} target={@target} kind="condition" />
    """
  end

  defp condition_fields(%{row: %{"type" => "first_order"}} = assigns) do
    ~H"""
    <p class="text-xs text-base-content/60">
      {gettext(
        "Only a signed-in customer with no previous non-cancelled website order in this branch qualifies. Choose any reward below."
      )}
    </p>
    """
  end

  defp condition_fields(%{row: %{"type" => "has"}} = assigns) do
    ~H"""
    <.product_and_count
      prefix={"builder[conditions][#{@index}]"}
      id={"builder-c#{@index}"}
      row={@row}
      products={@products}
      target={@target}
      kind="condition"
      index={@index}
    />
    """
  end

  defp condition_fields(%{row: %{"type" => "fulfillment"}} = assigns) do
    ~H"""
    <.pills
      name={"builder[conditions][#{@index}][values][]"}
      id={"builder-c#{@index}"}
      selected={@row["values"]}
      options={Enum.map(RulesBuilder.fulfillments(), &{OrderHelpers.fulfillment_label(&1), &1})}
    />
    """
  end

  defp condition_fields(%{row: %{"type" => "order_channel"}} = assigns) do
    ~H"""
    <.pills
      name={"builder[conditions][#{@index}][values][]"}
      id={"builder-c#{@index}"}
      selected={@row["values"]}
      options={[{"Android-приложение", "android"}, {"Веб-витрина", "web"}]}
    />
    """
  end

  defp condition_fields(%{row: %{"type" => "weekday"}} = assigns) do
    ~H"""
    <.pills
      name={"builder[conditions][#{@index}][values][]"}
      id={"builder-c#{@index}"}
      selected={@row["values"]}
      options={Enum.map(RulesBuilder.weekdays(), &{weekday_label(&1), &1})}
    />
    """
  end

  defp condition_fields(%{row: %{"type" => "time"}} = assigns) do
    ~H"""
    <div class="grid grid-cols-[auto_minmax(0,1fr)_auto_minmax(0,1fr)] items-center gap-2 [&>fieldset]:m-0 [&>fieldset]:p-0">
      <label for={"builder-c#{@index}-from"} class="text-sm text-base-content/60">
        {gettext("from")}
      </label>
      <.input
        type="time"
        class="staff-input staff-input-sm"
        name={"builder[conditions][#{@index}][from]"}
        value={@row["from"]}
        id={"builder-c#{@index}-from"}
      />
      <label for={"builder-c#{@index}-to"} class="text-sm text-base-content/60">
        {gettext("to")}
      </label>
      <.input
        type="time"
        class="staff-input staff-input-sm"
        name={"builder[conditions][#{@index}][to]"}
        value={@row["to"]}
        id={"builder-c#{@index}-to"}
      />
    </div>
    """
  end

  attr :row, :map, required: true
  attr :index, :integer, required: true
  attr :products, :list, required: true
  attr :target, :any, required: true

  defp effect_fields(%{row: %{"type" => type}} = assigns) when type in ~w(percent amount) do
    ~H"""
    <div class="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-2 [&>fieldset]:m-0 [&>fieldset]:p-0">
      <.input
        type={if @row["type"] == "percent", do: "number", else: "text"}
        {%{inputmode: if(@row["type"] == "percent", do: "numeric", else: "decimal")}}
        class="staff-input staff-input-sm"
        min="1"
        max={if @row["type"] == "percent", do: "100"}
        name={"builder[effects][#{@index}][value]"}
        value={@row["value"]}
        id={"builder-e#{@index}-value"}
        aria-label={effect_label(@row["type"])}
        aria-describedby={"builder-e#{@index}-unit"}
        placeholder={if @row["type"] == "percent", do: "10", else: "300"}
      />
      <span id={"builder-e#{@index}-unit"} class="text-sm text-base-content/50">
        {if @row["type"] == "percent", do: "%", else: "₽"}
      </span>
    </div>

    <div class="staff-control-group w-full">
      <label
        :for={
          {label, value} <- [
            {gettext("Whole cart"), "cart"},
            {gettext("Selected products"), "products"}
          ]
        }
        class={[
          "staff-control-group-item staff-button staff-button-xs flex-1",
          @row["target"] == value && "staff-button-primary"
        ]}
      >
        <input
          type="radio"
          class="hidden"
          name={"builder[effects][#{@index}][target]"}
          value={value}
          checked={@row["target"] == value}
        />
        {label}
      </label>
    </div>

    <div
      :if={@row["type"] == "percent" and @row["target"] == "cart"}
      class="grid grid-cols-[auto_minmax(0,1fr)_auto] items-center gap-2 [&>fieldset]:m-0 [&>fieldset]:p-0"
    >
      <label for={"builder-e#{@index}-cap"} class="text-base-content/60 text-xs">
        {gettext("Max discount")}
      </label>
      <.input
        type="text"
        {%{inputmode: "decimal"}}
        class="staff-input staff-input-sm"
        name={"builder[effects][#{@index}][cap]"}
        value={@row["cap"]}
        id={"builder-e#{@index}-cap"}
        aria-describedby={"builder-e#{@index}-cap-unit"}
        placeholder={gettext("no limit")}
      />
      <span id={"builder-e#{@index}-cap-unit"} class="text-sm text-base-content/50">₽</span>
    </div>
    <input
      :if={@row["type"] == "percent" and @row["target"] != "cart"}
      type="hidden"
      name={"builder[effects][#{@index}][cap]"}
      value=""
    />

    <div :if={@row["target"] == "products"} class="space-y-2">
      <div class="flex flex-wrap gap-1">
        <span
          :for={slug <- @row["products"]}
          class="staff-badge staff-badge-primary staff-badge-outline gap-1 pr-1"
        >
          <input type="hidden" name={"builder[effects][#{@index}][products][]"} value={slug} />
          {product_name(@products, slug)}
          <.button
            type="button"
            variant="danger"
            class="staff-button-xs"
            aria-label={gettext("Remove product")}
            phx-click="remove_product"
            phx-value-index={@index}
            phx-value-slug={slug}
            phx-target={@target}
          >
            <.icon name="hero-x-mark" class="size-3" />
          </.button>
        </span>
      </div>
      <input type="hidden" name={"builder[effects][#{@index}][products][]"} value="" />
      <.button
        variant="outline"
        id={"builder-e#{@index}-picker"}
        type="button"
        class="staff-button-sm"
        phx-click={JS.push_focus() |> JS.push("open_product_picker", target: @target)}
        phx-value-kind="effect"
        phx-value-index={@index}
        phx-target={@target}
      >{gettext("+ Add product")}</.button>
    </div>
    """
  end

  defp effect_fields(%{row: %{"type" => "gift_any"}} = assigns) do
    ~H"""
    <.list_and_count row={@row} index={@index} products={@products} target={@target} kind="effect" />
    """
  end

  defp effect_fields(%{row: %{"type" => "gift"}} = assigns) do
    ~H"""
    <.product_and_count
      prefix={"builder[effects][#{@index}]"}
      id={"builder-e#{@index}"}
      row={@row}
      products={@products}
      target={@target}
      kind="effect"
      index={@index}
    />
    """
  end

  defp effect_fields(%{row: %{"type" => "price"}} = assigns) do
    ~H"""
    <div class="grid grid-cols-[minmax(0,1fr)_minmax(0,7rem)_auto] items-center gap-2 [&>fieldset]:m-0 [&>fieldset]:p-0">
      <input type="hidden" name={"builder[effects][#{@index}][product]"} value={@row["product"]} />
      <.button
        variant="outline"
        id={"builder-e#{@index}-picker"}
        type="button"
        class="staff-button-sm"
        phx-click={JS.push_focus() |> JS.push("open_product_picker", target: @target)}
        phx-value-kind="effect"
        phx-value-index={@index}
        phx-target={@target}
      >{product_name(@products, @row["product"]) || gettext("Choose a product")}</.button>
      <.input
        type="text"
        {%{inputmode: "decimal"}}
        class="staff-input staff-input-sm"
        name={"builder[effects][#{@index}][price]"}
        value={@row["price"]}
        id={"builder-e#{@index}-price"}
        aria-label={gettext("Special price")}
        aria-describedby={"builder-e#{@index}-price-unit"}
        placeholder="399"
      />
      <span id={"builder-e#{@index}-price-unit"} class="text-sm text-base-content/50">₽</span>
    </div>
    """
  end

  attr :row, :map, required: true
  attr :index, :integer, required: true
  attr :products, :list, required: true
  attr :target, :any, required: true
  attr :kind, :string, required: true

  defp list_and_count(assigns) do
    assigns = assign(assigns, :prefix, "builder[#{assigns.kind}s][#{assigns.index}]")

    ~H"""
    <div class="space-y-2">
      <div class="flex flex-wrap gap-1">
        <span
          :for={slug <- @row["products"]}
          class="staff-badge staff-badge-primary staff-badge-outline gap-1"
        >
          <input type="hidden" name={@prefix <> "[products][]"} value={slug} />
          {product_name(@products, slug)}
          <.button
            type="button"
            variant="danger"
            class="staff-button-xs"
            aria-label={gettext("Remove product")}
            phx-click="remove_product"
            phx-target={@target}
            phx-value-kind={@kind}
            phx-value-index={@index}
            phx-value-slug={slug}
          >
            <.icon name="hero-x-mark" class="size-3" />
          </.button>
        </span>
      </div>
      <input type="hidden" name={@prefix <> "[products][]"} value="" />
      <.button
        variant="outline"
        id={"#{@kind}-#{@index}-picker"}
        type="button"
        class="staff-button-sm"
        phx-click={JS.push_focus() |> JS.push("open_product_picker", target: @target)}
        phx-value-kind={@kind}
        phx-value-index={@index}
        phx-target={@target}
      >{gettext("+ Add product")}</.button>
      <.input
        type="number"
        id={"#{@kind}-#{@index}-count"}
        name={@prefix <> "[count]"}
        value={@row["count"]}
        min="1"
        max="99"
        label={gettext("Number of items")}
      />
    </div>
    """
  end

  attr :prefix, :string, required: true
  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :products, :list, required: true
  attr :target, :any, required: true
  attr :kind, :string, required: true
  attr :index, :integer, required: true

  defp product_and_count(assigns) do
    ~H"""
    <div class="grid grid-cols-[minmax(0,1fr)_auto_minmax(0,6rem)] items-center gap-2 [&>fieldset]:m-0 [&>fieldset]:p-0">
      <input type="hidden" name={"#{@prefix}[product]"} value={@row["product"]} />
      <.button
        variant="outline"
        id={"#{@id}-picker"}
        type="button"
        class="staff-button-sm"
        phx-click={JS.push_focus() |> JS.push("open_product_picker", target: @target)}
        phx-value-kind={@kind}
        phx-value-index={@index}
        phx-target={@target}
      >{product_name(@products, @row["product"]) || gettext("Choose a product")}</.button>
      <span aria-hidden="true" class="text-sm text-base-content/50">×</span>
      <.input
        type="number"
        class="staff-input staff-input-sm"
        min="1"
        max="99"
        name={"#{@prefix}[count]"}
        value={@row["count"]}
        id={"#{@id}-count"}
        aria-label={gettext("Number of items")}
      />
    </div>
    """
  end

  attr :name, :string, required: true
  attr :id, :string, required: true
  attr :selected, :list, required: true
  attr :options, :list, required: true

  defp pills(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-1.5">
      <input type="hidden" name={@name} value="" />
      <label
        :for={{label, value} <- @options}
        class={[
          "staff-button staff-button-xs",
          if(value in @selected,
            do: "staff-button-primary",
            else: "staff-button-outline border-base-300"
          )
        ]}
      >
        <input
          type="checkbox"
          class="hidden"
          name={@name}
          value={value}
          id={"#{@id}-#{value}"}
          checked={value in @selected}
        />
        {label}
      </label>
    </div>
    """
  end

  defp certificate_error({:frontpad, "invalid_certificate"}),
    do: "Сертификат не найден или недействителен"

  defp certificate_error({:throttled, _}),
    do: "Слишком частые запросы. Повторите через несколько секунд"

  defp certificate_error(:unsupported_provider),
    do: "Проверка сертификатов этой CRM пока не поддерживается"

  defp certificate_error(:inactive_provider), do: "Выбранная CRM не подключена к заказам сайта"
  defp certificate_error(:feature_disabled), do: "Доступ к интеграции отключён"
  defp certificate_error(:invalid_code), do: "Укажите номер сертификата (не более 20 символов)"
  defp certificate_error(:product_not_found), do: "Товар сертификата не найден в каталоге филиала"
  defp certificate_error(_), do: "Не удалось проверить сертификат в CRM"

  defp certificate_label(%{"type" => "percent", "sale" => sale}), do: "скидка #{sale}%"

  defp certificate_label(%{"type" => "amount", "amount" => amount}),
    do: "скидка #{Delivest.Money.format(amount)}"

  defp certificate_label(%{
         "type" => "product",
         "name" => name,
         "product_id" => article,
         "price" => price
       }),
       do: "#{name}, артикул #{article}, цена #{Delivest.Money.format(price)}"

  defp certificate_save_token(%{reward_mode: :manual, certificate_original: nil}), do: nil
  defp certificate_save_token(%{reward_mode: :manual}), do: ""

  defp certificate_save_token(%{
         certificate_legacy_unchanged: true,
         certificate_code: code,
         certificate_original: %{"code" => code},
         certificate_token: nil
       }),
       do: nil

  defp certificate_save_token(%{certificate_token: token}) when is_binary(token), do: token
  defp certificate_save_token(_assigns), do: :unverified

  defp certificate_available?(branch_id) do
    settings = Crm.get_branch_settings(branch_id)

    StaffAccess.allowed?(:frontpad) and
      BranchSettings.provider_for(settings, :app) == :frontpad and
      Frontpad.configured?(settings.frontpad)
  end
end
