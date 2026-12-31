defmodule DelivestWeb.Staff.PromotionLive.Promotions do
  use DelivestWeb, :live_view

  alias Delivest.{Identity, Net, Promo}
  alias Delivest.Promo.{Dsl, Promotion, Strategy, Usage}
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  alias DelivestWeb.Staff.PromotionLive.{
    IssuedCodesComponent,
    ProductSaleFormComponent,
    PromotionFormComponent,
    PromotionHelpers,
    RulesText
  }

  on_mount {DelivestWeb.Hooks.Permission, "promotions.read"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       branch_id: socket.assigns.current_branch.id,
       promotion: nil,
       template: nil,
       to_delete: nil
     )
     |> load()}
  end

  @impl true
  def handle_params(params, url, socket) do
    if params["branch_slug"] != socket.assigns.current_branch.slug do
      target = URI.parse(url)
      path = target.path <> if(target.query, do: "?" <> target.query, else: "")
      {:noreply, push_navigate(socket, to: path)}
    else
      {:noreply, apply_action(socket, socket.assigns.live_action, params)}
    end
  end

  defp apply_action(socket, :index, _params),
    do: assign(socket, page_title: gettext("Discounts & promo codes"), promotion: nil)

  defp apply_action(socket, :new, _params) do
    if can?(socket, "promotions.create"),
      do: assign(socket, page_title: gettext("What would you like to create?"), promotion: nil),
      else: deny(socket)
  end

  defp apply_action(socket, :first_order, _params) do
    if can?(socket, "promotions.create"),
      do:
        push_patch(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/promotions/new/full"),
      else: deny(socket)
  end

  defp apply_action(socket, :full, params) do
    template =
      if params["template"] in ~w(gift_threshold bundle pickup), do: params["template"], else: nil

    if can?(socket, "promotions.create"),
      do:
        assign(socket,
          template: template,
          page_title: template_title(template, params["kind"]),
          promotion: %Promotion{
            branch_id: socket.assigns.branch_id,
            kind: if(params["kind"] == "automatic", do: :automatic, else: :public_code)
          }
        ),
      else: deny(socket)
  end

  defp apply_action(socket, :sale, _params) do
    if can?(socket, "promotions.create"),
      do: assign(socket, page_title: gettext("Product discount"), promotion: nil, template: nil),
      else: deny(socket)
  end

  defp apply_action(socket, action, %{"id" => id}) when action in [:edit, :codes] do
    with true <- can?(socket, "promotions.update"),
         {:ok, promotion} <-
           Promo.get_promotion(socket.assigns.current_staff, socket.assigns.branch_id, id) do
      assign(socket, page_title: title(action, promotion), promotion: promotion, template: nil)
    else
      _ -> deny(socket)
    end
  end

  defp title(:edit, promotion), do: gettext("Edit «%{name}»", name: promotion.name)
  defp title(:codes, promotion), do: gettext("Codes «%{name}»", name: promotion.name)

  defp template_title("gift_threshold", _kind), do: gettext("Gift above a cart total")
  defp template_title("bundle", _kind), do: gettext("Bundle discount")
  defp template_title("pickup", _kind), do: gettext("Pickup promo code")
  defp template_title(_, "automatic"), do: gettext("Automatic promotion")
  defp template_title(_, _kind), do: gettext("Create promo code")

  @impl true
  def handle_event("toggle", %{"id" => id}, socket) do
    with_promotion(
      socket,
      id,
      &Promo.toggle_promotion(Identity.fresh_staff(socket.assigns.current_staff), &1)
    )
  end

  def handle_event("delete_click", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.promotions, &(&1.id == id)) do
      nil -> {:noreply, socket}
      promotion -> {:noreply, assign(socket, to_delete: promotion)}
    end
  end

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, to_delete: nil)}

  def handle_event("confirm_delete", _params, %{assigns: %{to_delete: promotion}} = socket) do
    case Promo.delete_promotion(Identity.fresh_staff(socket.assigns.current_staff), promotion) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Promotion deleted"))
         |> assign(to_delete: nil)
         |> load()}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Failed to delete promotion"))
         |> assign(to_delete: nil)}
    end
  end

  @impl true
  def handle_info({component, {:saved, _promotion}}, socket)
      when component in [PromotionFormComponent, ProductSaleFormComponent] do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Promotion saved"))
     |> load()
     |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/promotions")}
  end

  defp with_promotion(socket, id, fun) do
    with %Promotion{} = promotion <- Enum.find(socket.assigns.promotions, &(&1.id == id)),
         {:ok, _} <- fun.(promotion) do
      {:noreply, load(socket)}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Action failed"))}
    end
  end

  defp load(socket) do
    case Promo.list_promotions(socket.assigns.current_staff, socket.assigns.branch_id) do
      {:ok, promotions} ->
        assign(socket,
          promotions: promotions,
          summaries: summaries(promotions, socket.assigns.branch_id),
          usage: Promo.promotions_usage(promotions),
          now: DateTime.utc_now()
        )

      {:error, _} ->
        assign(socket, promotions: [], summaries: %{}, usage: %Usage{}, now: DateTime.utc_now())
    end
  end

  defp summaries(promotions, branch_id) do
    strategies =
      for promotion <- promotions,
          {:ok, strategy} <- [Dsl.parse(promotion.rules)],
          into: %{},
          do: {promotion.id, strategy}

    names =
      branch_id
      |> Net.list_branch_products_by_slugs(
        strategies
        |> Map.values()
        |> Enum.flat_map(&Strategy.slugs/1)
        |> Enum.uniq()
      )
      |> Map.new(fn {slug, product} -> {slug, product.name} end)

    Map.new(strategies, fn {id, strategy} -> {id, RulesText.describe(strategy, names)} end)
  end

  defp deny(socket) do
    socket
    |> put_flash(:error, gettext("You don't have permission to perform this action."))
    |> push_patch(to: ~p"/staff/b/#{socket.assigns.current_branch}/promotions")
  end

  defp can?(socket, permission), do: Identity.can?(socket.assigns.current_staff, permission)

  def staff_back_item(%{live_action: action} = assigns)
      when action in [:new, :full, :first_order, :edit],
      do: %{path: ~p"/staff/b/#{assigns.current_branch}/promotions", label: gettext("Promotions")}

  def staff_back_item(_assigns), do: false

  def staff_page_header(assigns) do
    ~H"""
    <div :if={@promotion && @live_action in [:full, :edit]}>
      <.page_header
        navigation_label={gettext("Marketing areas")}
        subtitle={gettext("Discounts & promo codes")}
      >
        <:actions>
          <.button
            variant="primary"
            id="promotion-save"
            type="submit"
            form="promotion-form"
            data-staff-save={if @live_action == :edit, do: "edit", else: "create"}
            phx-disable-with={gettext("Saving...")}
          >
            {gettext("Save")}
          </.button>
        </:actions>
      </.page_header>
    </div>
    <div :if={@live_action == :new}>
      <.page_header
        navigation_label={gettext("Marketing areas")}
        subtitle={gettext("Discounts & promo codes")}
      >
      </.page_header>
    </div>
    <div :if={@live_action not in [:new, :full, :first_order, :edit]}>
      <.page_header
        navigation_label={gettext("Marketing areas")}
        subtitle={gettext("Automatic promotions, sale prices, public and personal promo codes.")}
      >
        <:actions>
          <.button
            :if={Identity.can?(@current_staff, "promotions.create")}
            variant="outline"
            patch={~p"/staff/b/#{@current_branch}/promotions/new"}
            id="new-promotion"
          >
            <.icon name="hero-plus" class="size-5" /> {gettext("Create")}
          </.button>
        </:actions>
        <:more_actions :if={@promotions != []}>
          <.table_columns_menu
            id="promotions"
            staff_id={to_string(@current_staff.id)}
            columns={[
              %{key: "column-0", label: gettext("Name")},
              %{key: "column-1", label: gettext("Status")},
              %{key: "column-2", label: gettext("Used")}
            ]}
          />
        </:more_actions>
      </.page_header>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      :if={@promotion && @live_action in [:full, :edit]}
      id="promotion-editor"
      class="space-y-6"
    >
      <.live_component
        module={PromotionFormComponent}
        id={@promotion.id || "#{@live_action}-#{@promotion.kind}-#{@template}"}
        action={if(@live_action == :edit, do: :edit, else: :new)}
        scenario={if(@live_action == :edit, do: :edit, else: @promotion.kind)}
        template={if(@live_action == :edit, do: nil, else: @template)}
        promotion={@promotion}
        branch_id={@branch_id}
        current_staff={@current_staff}
        patch={~p"/staff/b/#{@current_branch}/promotions"}
      />
    </div>

    <div
      :if={@live_action == :new}
      id="promotion-scenarios"
      class="space-y-6"
    >
      <div class="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        <.link
          id="scenario-full"
          patch={~p"/staff/b/#{@current_branch}/promotions/new/full"}
          class="rounded-box border border-base-300 bg-base-100 p-6 hover:border-primary transition-colors space-y-3"
        >
          <.icon name="hero-ticket" class="size-8 text-primary" />
          <h2 class="font-bold text-lg">{gettext("Create promo code")}</h2>
          <p class="text-sm text-base-content/60">
            {gettext("Choose a reward, conditions and how to issue the code.")}
          </p>
        </.link>
        <.link
          id="scenario-product"
          patch={~p"/staff/b/#{@current_branch}/promotions/sale"}
          class="rounded-box border border-base-300 bg-base-100 p-6 hover:border-primary transition-colors space-y-3"
        >
          <.icon name="hero-tag" class="size-8 text-primary" />
          <h2 class="font-bold text-lg">{gettext("Product discount")}</h2>
          <p class="text-sm text-base-content/60">
            {gettext("Choose products, a discount and how customers receive it.")}
          </p>
        </.link>
        <.link
          id="scenario-gift-threshold"
          patch={~p"/staff/b/#{@current_branch}/promotions/new/full?template=gift_threshold"}
          class="rounded-box border border-base-300 bg-base-100 p-6 hover:border-primary transition-colors space-y-3"
        >
          <.icon name="hero-gift" class="size-8 text-primary" />
          <h2 class="font-bold text-lg">{gettext("Gift above a cart total")}</h2>
          <p class="text-sm text-base-content/60">
            {gettext("Set a cart minimum and choose a gift.")}
          </p>
        </.link>
        <.link
          id="scenario-bundle"
          patch={~p"/staff/b/#{@current_branch}/promotions/new/full?template=bundle"}
          class="rounded-box border border-base-300 bg-base-100 p-6 hover:border-primary transition-colors space-y-3"
        >
          <.icon name="hero-shopping-bag" class="size-8 text-primary" />
          <h2 class="font-bold text-lg">{gettext("Bundle discount")}</h2>
          <p class="text-sm text-base-content/60">
            {gettext("Discount on an order with two chosen products.")}
          </p>
        </.link>
        <.link
          id="scenario-pickup"
          patch={~p"/staff/b/#{@current_branch}/promotions/new/full?template=pickup"}
          class="rounded-box border border-base-300 bg-base-100 p-6 hover:border-primary transition-colors space-y-3"
        >
          <.icon name="hero-truck" class="size-8 text-primary" />
          <h2 class="font-bold text-lg">{gettext("Pickup promo code")}</h2>
          <p class="text-sm text-base-content/60">{gettext("Choose a reward for pickup orders.")}</p>
        </.link>
      </div>
    </div>

    <div
      :if={@live_action not in [:new, :full, :first_order, :edit]}
      class="space-y-6"
    >
      <.empty_state
        :if={@promotions == []}
        icon="hero-receipt-percent"
        title={gettext("No promotions yet")}
      >
        {gettext("To put a product on sale, press «Product discount».")}
      </.empty_state>

      <.table
        :if={@promotions != []}
        id="promotions"
        show_column_chooser={false}
        rows={@promotions}
        row_id={&"promotion-#{&1.id}"}
      >
        <:col :let={promotion} key="column-0" label={gettext("Name")}>
          <div class="flex flex-wrap items-center gap-2">
            <.icon
              name={PromotionHelpers.kind_icon(promotion.kind)}
              class="size-4 text-base-content/60"
            />
            <span class="font-semibold">{promotion.name}</span>
            <span :if={promotion.combinable} class="staff-badge staff-badge-ghost staff-badge-sm">{gettext(
              "combinable"
            )}</span>
          </div>
          <% summary = @summaries[promotion.id] %>
          <p :if={summary} class="mt-1 text-sm text-base-content/70 line-clamp-2">
            <span :if={summary.condition}>{summary.condition} → </span>{Enum.join(
              summary.effects,
              "; "
            )}
          </p>
          <pre
            :if={!summary}
            class="mt-1 text-xs text-base-content/60 font-mono whitespace-pre-wrap line-clamp-2"
          >{promotion.rules}</pre>
        </:col>
        <:col :let={promotion} key="column-1" label={gettext("Status")}>
          <% state = PromotionHelpers.state(promotion, @now) %>
          <span class={["staff-badge staff-badge-sm", PromotionHelpers.state_class(state)]}>
            {PromotionHelpers.state_label(state)}
          </span>
          <span class="staff-badge staff-badge-ghost staff-badge-sm">{PromotionHelpers.kind_label(
            promotion.kind
          )}</span>
        </:col>
        <:col :let={promotion} key="column-2" label={gettext("Used")}>
          <span :if={promotion.code} class="staff-badge staff-badge-outline staff-badge-sm font-mono">{promotion.code}</span>
          <div class="text-sm">
            {gettext("Used")}: {PromotionHelpers.usage_label(
              Usage.total(@usage, promotion.id),
              promotion.usage_limit
            )}
            <span :if={promotion.starts_at || promotion.ends_at}>
              · {OrderHelpers.local_datetime(promotion.starts_at)} — {OrderHelpers.local_datetime(
                promotion.ends_at
              )}
            </span>
          </div>
        </:col>
        <:action :let={promotion}>
          <div class="flex items-center justify-end gap-1 sm:w-max">
            <input
              :if={Identity.can?(@current_staff, "promotions.update")}
              type="checkbox"
              class="staff-switch staff-switch-success staff-switch-sm"
              checked={promotion.enabled}
              phx-click="toggle"
              phx-value-id={promotion.id}
              aria-label={gettext("Enabled")}
            />
            <.button
              :if={
                promotion.kind == :personal_code and
                  Identity.can?(@current_staff, "promotions.update")
              }
              variant="icon"
              id={"promotion-codes-#{promotion.id}"}
              patch={~p"/staff/b/#{@current_branch}/promotions/#{promotion.id}/codes"}
              class="staff-button-sm text-primary"
              aria-label={gettext("Personal codes")}
              title={gettext("Personal codes")}
            >
              <.icon name="hero-ticket" class="size-5" />
            </.button>
            <.button
              :if={Identity.can?(@current_staff, "promotions.update")}
              variant="icon"
              patch={~p"/staff/b/#{@current_branch}/promotions/#{promotion.id}/edit"}
              class="staff-button-sm text-info"
              aria-label={gettext("Edit")}
              title={gettext("Edit")}
            >
              <.icon name="hero-pencil-square" class="size-5" />
            </.button>
            <.button
              :if={Identity.can?(@current_staff, "promotions.delete")}
              variant="icon"
              type="button"
              phx-click="delete_click"
              phx-value-id={promotion.id}
              class="staff-button-sm text-error"
              aria-label={gettext("Delete")}
              title={gettext("Delete")}
            >
              <.icon name="hero-trash" class="size-5" />
            </.button>
          </div>
        </:action>
      </.table>

      <.slide_over
        id="sale-slideover"
        show={@live_action == :sale}
        title={@page_title}
        on_close={JS.patch(~p"/staff/b/#{@current_branch}/promotions")}
      >
        <.live_component
          :if={@live_action == :sale}
          module={ProductSaleFormComponent}
          id="product-sale"
          branch_id={@branch_id}
          current_staff={@current_staff}
          patch={~p"/staff/b/#{@current_branch}/promotions"}
        />
      </.slide_over>

      <.slide_over
        id="codes-slideover"
        return_focus_id={@promotion && "promotion-codes-#{@promotion.id}"}
        show={@live_action == :codes}
        title={@page_title}
        on_close={JS.patch(~p"/staff/b/#{@current_branch}/promotions")}
      >
        <.live_component
          :if={@promotion && @live_action == :codes}
          module={IssuedCodesComponent}
          id={"codes-#{@promotion.id}"}
          promotion={@promotion}
          current_staff={@current_staff}
        />
      </.slide_over>

      <.modal
        id="delete-promotion-modal"
        show={@to_delete != nil}
        title={gettext("Delete promotion")}
        description={gettext("The promotion stops working immediately. Order history keeps it.")}
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_delete")}
        on_confirm={JS.push("confirm_delete")}
      />
    </div>
    """
  end
end
