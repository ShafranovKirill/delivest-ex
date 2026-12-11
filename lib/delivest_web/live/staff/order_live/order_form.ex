defmodule DelivestWeb.Staff.OrderLive.OrderForm do
  use DelivestWeb, :live_view

  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.{Identity, Net.Catalogs, Net.Modifiers}
  alias Delivest.Oms
  alias Delivest.Oms.Order

  alias DelivestWeb.Staff.OrderLive.{
    CartContext,
    KnownClient,
    OrderDraft,
    OrdersQuery,
    SaveErrors
  }

  alias DelivestWeb.Staff.PromotionLive.ReasonText

  alias DelivestWeb.Staff.OrderLive.Components.{
    CartComponent,
    CatalogComponent,
    DetailsComponent,
    FooterComponent,
    TabsComponent
  }

  on_mount {DelivestWeb.Hooks.Permission, "orders.create"}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns

    case OrderDraft.fetch_editable(staff, branch.id, id) do
      {:ok, order} ->
        {:ok, init(socket, OrderDraft.edit(order, connected?(socket)))}

      {:error, message} ->
        {:ok,
         socket
         |> put_flash(:error, message)
         |> redirect(to: ~p"/staff/b/#{socket.assigns.current_branch}/orders")}
    end
  end

  def mount(_params, _session, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns
    {:ok, init(socket, OrderDraft.new(staff, branch.id))}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, assign(socket, list_query: OrdersQuery.clean(params))}
  end

  defp init(socket, %{order: order, cart: cart, title: title}) do
    branch_id = socket.assigns.current_branch.id
    {:ok, categories} = Catalogs.get_menu_for_branch(branch_id)

    assign(socket,
      order: order,
      is_edit: order.id != nil,
      page_title: title,
      branch_id: branch_id,
      cart: cart,
      categories: categories,
      selected_category_id: nil,
      search_query: "",
      active_tab: :cart,
      mobile_cart_expanded: false,
      params: %{},
      list_query: %{},
      timing: if(order.cook_by, do: "scheduled", else: "asap"),
      known_client: KnownClient.find(order.customer_phone),
      picker: nil,
      form:
        to_form(
          Order.changeset(
            order,
            Map.merge(cook_by_input(order, branch_id), %{
              "branch_id" => branch_id,
              "cart_id" => cart.id
            })
          )
        )
    )
  end

  @impl true
  def handle_event("detach_cart", _params, socket) do
    case Oms.clear_cart(socket.assigns.cart.id) do
      {:ok, cart} ->
        {:noreply,
         socket |> assign(cart: cart) |> put_flash(:info, gettext("Cart has been cleared"))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to clear cart"))}
    end
  end

  def handle_event("switch_tab", %{"tab" => "cart"}, socket),
    do: {:noreply, assign(socket, active_tab: :cart)}

  def handle_event("switch_tab", %{"tab" => "details"}, socket),
    do: {:noreply, assign(socket, active_tab: :details)}

  def handle_event("toggle_mobile_cart", _params, socket) do
    {:noreply, assign(socket, mobile_cart_expanded: !socket.assigns.mobile_cart_expanded)}
  end

  def handle_event("select_category", %{"id" => id}, socket) do
    {:noreply, assign(socket, selected_category_id: if(id == "", do: nil, else: id))}
  end

  def handle_event("search_products", %{"search" => %{"query" => query}}, socket) do
    {:noreply, assign(socket, search_query: query)}
  end

  def handle_event("add_item", %{"product-id" => key}, socket) do
    {product_id, modifier_key} = Oms.Carts.parse_item_key(key)
    groups = Map.get(Modifiers.for_products([product_id]), product_id, [])

    cond do
      modifier_key != "" ->
        add(socket, product_id, selection(socket.assigns.cart, key))

      groups != [] ->
        {:noreply,
         assign(socket,
           picker: %{product_id: product_id, groups: groups, chosen: nil, errors: %{}, error: nil}
         )}

      true ->
        add(socket, product_id, nil)
    end
  end

  def handle_event(
        "pick_modifiers",
        %{"modifiers" => params},
        %{assigns: %{picker: picker}} = socket
      )
      when is_map(params) and not is_nil(picker) do
    chosen =
      params
      |> Map.values()
      |> Enum.flat_map(&List.wrap/1)
      |> Enum.filter(&(is_binary(&1) and &1 != ""))

    case Oms.Carts.add_item(socket.assigns.cart.id, picker.product_id, 1, chosen) do
      {:ok, _item, cart} ->
        {:noreply, assign(socket, cart: cart, picker: nil)}

      {:error, reason} ->
        stopped = Modifiers.stopped_ids(socket.assigns.branch_id)

        errors =
          Map.new(picker.groups, fn group ->
            group_ids = MapSet.new(group.modifiers, & &1.id)
            selection = Enum.filter(chosen, &MapSet.member?(group_ids, &1))

            error =
              case Modifiers.resolve([group], selection, stopped) do
                {:ok, _choices} -> nil
                {:error, error} -> modifier_error(error)
              end

            {group.id, error}
          end)

        {:noreply,
         assign(socket,
           picker: %{picker | chosen: chosen, errors: errors, error: modifier_error(reason)}
         )}
    end
  end

  def handle_event("pick_modifiers", _params, socket), do: {:noreply, socket}

  def handle_event("close_picker", _params, socket), do: {:noreply, assign(socket, picker: nil)}

  def handle_event("remove_item", %{"product-id" => product_id}, socket) do
    socket.assigns.cart.id |> Oms.remove_item(product_id) |> assign_cart(socket)
  end

  def handle_event("delete_item", %{"product-id" => product_id}, socket) do
    socket.assigns.cart.id |> Oms.remove_item(product_id, all: true) |> assign_cart(socket)
  end

  def handle_event("out_of_stock", %{"product-id" => product_id}, socket) do
    cart = socket.assigns.cart

    title =
      cart.items
      |> Enum.find(&(Map.get(&1, :key, &1.product_id) == product_id))
      |> case do
        nil -> nil
        item -> item.name
      end

    case Oms.remove_item(cart.id, product_id, all: true) do
      {:ok, _status, cart} ->
        message =
          gettext("%{item} will be removed after saving, the client will be notified",
            item: title || gettext("The position")
          )

        {:noreply, socket |> assign(cart: cart) |> put_flash(:info, message)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to change the cart"))}
    end
  end

  def handle_event("apply_promo", %{"promo" => %{"code" => code}}, socket)
      when is_binary(code) and code != "" do
    case Oms.apply_promo_code(socket.assigns.cart.id, code) do
      {:ok, cart} ->
        {:noreply, assign(socket, cart: cart)}

      {:error, {:promo, reason}} ->
        {:noreply, put_flash(socket, :error, ReasonText.rejected(reason))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Promo code cannot be applied"))}
    end
  end

  def handle_event("apply_promo", _params, socket), do: {:noreply, socket}

  def handle_event("choose_gifts", %{"promotion_id" => id} = params, socket) do
    case params["products"] do
      [_ | _] = ids -> update_gifts(socket, id, ids)
      _ -> {:noreply, put_flash(socket, :error, gettext("Check the number of selected gifts"))}
    end
  end

  def handle_event("clear_gifts", %{"promotion_id" => id}, socket),
    do: update_gifts(socket, id, [])

  def handle_event("remove_promo", _params, socket) do
    case Oms.remove_promo_code(socket.assigns.cart.id) do
      {:ok, cart} -> {:noreply, assign(socket, cart: cart)}
      _error -> {:noreply, socket}
    end
  end

  def handle_event("validate_order", %{"order" => params}, socket),
    do: {:noreply, validate(socket, params)}

  def handle_event("use_address", %{"id" => id}, socket) do
    case KnownClient.address(socket.assigns.known_client, id) do
      nil ->
        {:noreply, socket}

      address ->
        params = Map.put(socket.assigns.params, "address", KnownClient.address_params(address))
        {:noreply, validate(socket, params)}
    end
  end

  def handle_event("save_order", %{"order" => params}, socket) do
    params = prepare(params, socket.assigns.known_client)
    socket = assign(socket, cart: CartContext.sync(socket.assigns.cart, params))

    params
    |> Map.put("cart_id", socket.assigns.cart.id)
    |> save(socket)
    |> handle_saved(socket)
  end

  defp update_gifts(socket, id, ids) do
    cart_id = socket.assigns.cart.id

    case Oms.choose_promotion_gifts(cart_id, id, ids) do
      {:ok, cart} ->
        {:noreply, assign(socket, cart: cart)}

      {:error, reason} ->
        message =
          if reason == {:promo, :gift_invalid},
            do: gettext("Check the number of selected gifts"),
            else: SaveErrors.message(:promo_gift_not_available)

        {:noreply,
         socket
         |> assign(cart: Oms.get_cart_by_id(cart_id, force: true) || socket.assigns.cart)
         |> put_flash(:error, message)}
    end
  end

  defp validate(socket, params) do
    known_client = known_client(socket.assigns, params["customer_phone"])
    params = prepare(params, known_client)

    changeset =
      socket.assigns.order
      |> Order.changeset(
        Map.merge(params, %{
          "branch_id" => socket.assigns.branch_id,
          "cart_id" => socket.assigns.cart.id
        })
      )
      |> Map.put(:action, :validate)
      |> validate_address()

    assign(socket,
      cart: CartContext.sync(socket.assigns.cart, params),
      params: params,
      timing: Map.get(params, "timing", socket.assigns.timing),
      known_client: known_client,
      form: to_form(changeset)
    )
  end

  defp known_client(%{known_client: %{client: %{phone: phone}} = known}, phone), do: known
  defp known_client(_assigns, phone), do: KnownClient.find(phone)

  defp prepare(params, known_client) do
    params
    |> clear_time()
    |> fill_name(known_client)
  end

  defp cook_by_input(%Order{cook_by: nil}, _branch_id), do: %{}

  defp cook_by_input(%Order{cook_by: cook_by}, branch_id),
    do: %{"cook_by" => Delivest.LocalTime.input(cook_by, branch_id)}

  defp clear_time(%{"timing" => "asap"} = params), do: Map.put(params, "cook_by", "")
  defp clear_time(params), do: params

  defp fill_name(%{"customer_name" => name} = params, %KnownClient{client: %{name: known}})
       when name in [nil, ""] and is_binary(known),
       do: Map.put(params, "customer_name", known)

  defp fill_name(params, _known_client), do: params

  defp add(socket, product_id, selection) do
    case Oms.Carts.add_item(socket.assigns.cart.id, product_id, 1, selection) do
      {:ok, _item, cart} ->
        {:noreply, assign(socket, cart: cart)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to add product to cart."))}
    end
  end

  defp modifier_error(:modifiers_required), do: "Выберите необходимое количество вариантов"
  defp modifier_error(:modifiers_limit), do: "Выбрано слишком много вариантов"
  defp modifier_error(:modifier_unavailable), do: "Один из вариантов недоступен"
  defp modifier_error(_reason), do: gettext("Failed to add product to cart.")

  defp selection(cart, key) do
    case Enum.find(cart.items, &(Map.get(&1, :key) == key)) do
      %{modifiers: modifiers} -> Enum.map(modifiers, &%{"id" => &1.id, "quantity" => &1.quantity})
      _missing -> nil
    end
  end

  defp assign_cart({:ok, _status, cart}, socket), do: {:noreply, assign(socket, cart: cart)}
  defp assign_cart({:error, _reason}, socket), do: {:noreply, socket}

  defp validate_address(changeset) do
    case Ecto.Changeset.get_change(changeset, :address) do
      %Ecto.Changeset{} = address ->
        Ecto.Changeset.put_change(changeset, :address, %{address | action: :validate})

      _ ->
        changeset
    end
  end

  defp save(params, %{assigns: %{order: %Order{id: nil}} = assigns}) do
    actor = Identity.fresh_staff(assigns.current_staff)

    with :ok <- Identity.authorize(actor, "orders.create", assigns.branch_id) do
      params
      |> Map.put("branch_id", assigns.branch_id)
      |> Map.put("staff_id", actor.id)
      |> Oms.create_order(actor: actor, source: "staff", auto_accept: true)
    end
  end

  defp save(params, %{assigns: %{order: order} = assigns}) do
    actor = Identity.fresh_staff(assigns.current_staff)

    with :ok <- Identity.authorize(actor, "orders.update", assigns.branch_id) do
      Oms.update_order(order, params, actor: actor)
    end
  end

  defp handle_saved({:ok, _order}, socket) do
    message =
      if socket.assigns.is_edit,
        do: gettext("Order updated successfully"),
        else: gettext("Order created successfully")

    {:noreply,
     socket
     |> put_flash(:info, message)
     |> push_event("staff:form-saved", %{})
     |> push_navigate(to: orders_path(socket))}
  end

  defp handle_saved({:error, _step, %Ecto.Changeset{data: %Order{}} = changeset}, socket) do
    {:noreply,
     socket |> put_flash(:error, gettext("Validation error")) |> assign(form: to_form(changeset))}
  end

  defp handle_saved({:error, _step, reason}, socket), do: handle_saved({:error, reason}, socket)

  defp handle_saved({:error, reason}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, SaveErrors.message(reason))
     |> assign(
       cart: Oms.get_cart_by_id(socket.assigns.cart.id, force: true) || socket.assigns.cart
     )}
  end

  defp orders_path(socket),
    do: ~p"/staff/b/#{socket.assigns.current_branch}/orders?#{socket.assigns.list_query}"

  def staff_page_header(assigns) do
    ~H""
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="order-workspace"
      class="flex h-full min-h-0 w-full flex-col gap-2 overflow-clip bg-base-200 lg:flex-row lg:gap-3"
    >
      <div class="lg:hidden shrink-0 bg-base-100 p-2 rounded-box border border-base-300 shadow-sm">
        <div class="mb-2 flex items-center gap-2">
          <.link
            navigate={~p"/staff/b/#{@current_branch}/orders?#{@list_query}"}
            class="staff-button staff-button-ghost staff-button-sm staff-icon-button"
            aria-label={gettext("Back")}
          >
            <.icon name="hero-arrow-left" class="size-4" />
          </.link>
          <h1 class="text-base font-semibold">{@page_title}</h1>
        </div>
        <TabsComponent.render_tabs
          active_tab={@active_tab}
          quantity={@cart.total_quantity}
          cart_label="Меню и корзина"
          details_label="Оформление"
          compact
        />
      </div>

      <div class={[
        "flex min-h-0 w-full flex-1 flex-col overflow-clip rounded-box border border-base-300 bg-base-100 shadow-sm lg:min-w-0 lg:flex-1",
        @active_tab != :cart && "hidden lg:flex"
      ]}>
        <div class="hidden items-center gap-2 border-b border-base-300 px-3 py-2 lg:flex">
          <.link
            navigate={~p"/staff/b/#{@current_branch}/orders?#{@list_query}"}
            class="staff-button staff-button-ghost staff-button-sm staff-icon-button"
            aria-label={gettext("Back")}
          >
            <.icon name="hero-arrow-left" class="size-4" />
          </.link>
          <h1 class="text-base font-semibold">{@page_title}</h1>
        </div>
        <CatalogComponent.render_catalog
          categories={@categories}
          selected_category_id={@selected_category_id}
          search_query={@search_query}
          cart={@cart}
          mobile_cart_expanded={@mobile_cart_expanded}
          out_of_stock={@is_edit}
        />
      </div>

      <div class={[
        "flex min-h-0 w-full flex-1 flex-col overflow-clip rounded-box border border-base-300 bg-base-100 shadow-sm lg:w-[clamp(25rem,36%,34rem)] lg:flex-none",
        @active_tab != :details && "hidden lg:flex"
      ]}>
        <div
          id="order-checkout-scroll"
          class="min-h-0 flex-1 overflow-y-auto overscroll-y-contain bg-base-200/60 p-2.5 sm:p-3 space-y-3"
        >
          <div class="hidden rounded-xl border border-base-300 bg-base-100 p-3.5 lg:block">
            <CartComponent.render_items cart={@cart} out_of_stock={@is_edit} />
          </div>
          <CartComponent.render_summary cart={@cart} />
          <CartComponent.render_promo id="cart-promo" cart={@cart} />
          <DetailsComponent.render_form form={@form} known_client={@known_client} timing={@timing} />
        </div>

        <FooterComponent.render_footer cart={@cart} is_edit={@is_edit} />
      </div>

      <dialog
        :if={@picker}
        id="modifier-picker"
        class="staff-dialog"
        phx-hook="FoundationDialog"
        phx-mounted={JS.ignore_attributes("open")}
        aria-labelledby="modifier-picker-title"
      >
        <form
          id="order-modifier-form"
          phx-submit="pick_modifiers"
          class="staff-dialog-content space-y-4"
        >
          <h2 id="modifier-picker-title" class="text-lg font-semibold">{gettext("Modifiers")}</h2>
          <p
            :if={@picker.error && !Enum.any?(@picker.errors, fn {_group, error} -> error != nil end)}
            role="alert"
            class="text-sm text-error"
          >
            {@picker.error}
          </p>
          <fieldset
            :for={group <- @picker.groups}
            class="space-y-1"
            aria-describedby={@picker.errors[group.id] && "modifier-error-#{group.id}"}
          >
            <legend class="font-bold">
              {group.name}
              <span class="text-xs font-normal text-base-content/60">
                {gettext("from %{min} to %{max}", min: group.min, max: group.max)}
              </span>
            </legend>
            <input type="hidden" name={"modifiers[#{group.id}][]"} value="" />
            <label :for={modifier <- group.modifiers} class="flex items-center gap-2">
              <input
                type={if group.max == 1, do: "radio", else: "checkbox"}
                name={"modifiers[#{group.id}][]"}
                value={modifier.id}
                checked={
                  if(is_nil(@picker.chosen),
                    do: modifier.is_default,
                    else: modifier.id in @picker.chosen
                  )
                }
                class={
                  if group.max == 1,
                    do: "staff-radio staff-radio-sm",
                    else: "staff-checkbox staff-checkbox-sm"
                }
              />
              <span class="flex-1">{modifier.name}</span>
              <span :if={modifier.price > 0} class="font-mono text-sm">
                +{Delivest.Money.format(modifier.price)}
              </span>
            </label>
            <p
              :if={@picker.errors[group.id]}
              id={"modifier-error-#{group.id}"}
              role="alert"
              class="text-sm text-error"
            >
              {@picker.errors[group.id]}
            </p>
          </fieldset>
          <div class="staff-dialog-footer">
            <button
              type="button"
              data-dialog-dismiss
              phx-click="close_picker"
              class="staff-button staff-button-ghost"
            >
              {gettext("Cancel")}
            </button>
            <button
              type="submit"
              class="staff-button staff-button-primary"
              phx-disable-with={gettext("Saving…")}
            >{gettext("Add")}</button>
          </div>
        </form>
      </dialog>
    </div>
    """
  end
end
