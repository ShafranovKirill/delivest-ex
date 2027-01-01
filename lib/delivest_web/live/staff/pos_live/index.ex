defmodule DelivestWeb.Staff.PosLive.Index do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.FoundationComponents, only: [confirm_dialog: 1]

  alias Delivest.{Identity, Money, Oms, Pos}
  alias Delivest.Net.Modifiers
  alias Delivest.Storefront
  alias Delivest.Oms.{Carts, Order, Orders}
  alias DelivestWeb.Staff.OrderLive.{SaveErrors, StatusErrors}

  @impl true
  def mount(_params, _session, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns
    {:ok, branch} = Identity.get_branch(branch.id, preload: :info)

    if Pos.available?(branch) do
      if connected?(socket), do: Orders.subscribe(branch.id)
      {:ok, categories} = Storefront.get_menu_for_branch(branch.id)
      {:ok, cart} = Pos.cart(staff, branch.id)

      {:ok,
       socket
       |> assign(
         page_title: gettext("POS"),
         categories: categories,
         category_id: nil,
         query: "",
         picker: nil,
         screen: :sale,
         method: "cash",
         cash_given: nil,
         cash_input: "",
         cash_invalid: false,
         clear_check: false,
         done: nil,
         ready: Pos.ready(branch.id)
       )
       |> assign_cart(cart)}
    else
      {:ok,
       socket
       |> put_flash(:error, gettext("The branch works on the POS of its CRM"))
       |> redirect(to: ~p"/staff/b/#{branch}/dashboard")}
    end
  end

  @impl true
  def handle_event("category", %{"id" => id}, socket),
    do: {:noreply, assign(socket, category_id: if(id == "", do: nil, else: id))}

  def handle_event("search", %{"query" => query}, socket),
    do: {:noreply, assign(socket, query: query)}

  def handle_event("add", %{"id" => id}, socket) do
    case Map.get(Modifiers.for_products([id]), id, []) do
      [] ->
        add(socket, id, nil)

      groups ->
        {:noreply,
         assign(socket, picker: %{product_id: id, groups: groups, chosen: nil, error: nil})}
    end
  end

  def handle_event(
        "pick",
        params,
        %{assigns: %{picker: %{product_id: product_id} = picker}} = socket
      ) do
    chosen =
      params
      |> Map.get("modifiers", %{})
      |> Map.values()
      |> List.flatten()
      |> Enum.reject(&(&1 == ""))

    case Carts.add_item(socket.assigns.cart.id, product_id, 1, chosen) do
      {:ok, _item, cart} ->
        {:noreply, socket |> assign(picker: nil) |> assign_cart(cart)}

      {:error, reason} ->
        {:noreply, assign(socket, picker: %{picker | chosen: chosen, error: save_error(reason)})}
    end
  end

  def handle_event("pick", _params, socket), do: {:noreply, socket}

  def handle_event("close_picker", _params, socket), do: {:noreply, assign(socket, picker: nil)}

  def handle_event("more", %{"key" => key}, socket) do
    {product_id, _modifier_key} = Carts.parse_item_key(key)
    add(socket, product_id, selection(socket.assigns.cart, key))
  end

  def handle_event("less", %{"key" => key}, socket),
    do: socket.assigns.cart.id |> Oms.remove_item(key) |> cart_result(socket)

  def handle_event("request_clear", _params, socket),
    do: {:noreply, assign(socket, clear_check: socket.assigns.cart.items != [])}

  def handle_event("cancel_clear", _params, socket),
    do: {:noreply, assign(socket, clear_check: false)}

  def handle_event("clear", _params, %{assigns: %{clear_check: true}} = socket) do
    socket = assign(socket, clear_check: false)

    case Oms.clear_cart(socket.assigns.cart.id) do
      {:ok, cart} -> {:noreply, assign_cart(socket, cart)}
      _error -> {:noreply, socket}
    end
  end

  def handle_event("clear", _params, socket), do: {:noreply, socket}

  def handle_event("type", %{"type" => type}, socket) when type in ~w(dine_in pickup) do
    case Oms.update_cart_context(socket.assigns.cart.id, %{fulfillment_type: type, client_id: nil}) do
      {:ok, cart} -> {:noreply, assign_cart(socket, cart)}
      _error -> {:noreply, socket}
    end
  end

  def handle_event("promo", %{"code" => code}, socket) do
    case Oms.apply_promo_code(socket.assigns.cart.id, code) do
      {:ok, cart} -> {:noreply, assign_cart(socket, cart)}
      _ -> {:noreply, put_flash(socket, :error, gettext("Failed to save"))}
    end
  end

  def handle_event("remove_promo", _params, socket) do
    case Oms.remove_promo_code(socket.assigns.cart.id) do
      {:ok, cart} -> {:noreply, assign_cart(socket, cart)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("pay", _params, %{assigns: %{cart: %{items: [_ | _]}}} = socket),
    do:
      {:noreply,
       assign(socket,
         screen: :payment,
         method: "cash",
         cash_given: nil,
         cash_input: "",
         cash_invalid: false
       )}

  def handle_event("pay", _params, socket), do: {:noreply, socket}

  def handle_event("screen", %{"to" => to}, socket) when to in ~w(sale handout),
    do: {:noreply, assign(socket, screen: String.to_existing_atom(to), done: nil)}

  def handle_event("method", %{"method" => method}, socket) when method in ~w(cash card),
    do: {:noreply, assign(socket, method: method)}

  def handle_event("cash", %{"cash" => value}, socket) do
    case Money.parse(value) do
      {:ok, amount} when amount >= 0 ->
        {:noreply, assign(socket, cash_given: amount, cash_input: value, cash_invalid: false)}

      _error ->
        {:noreply,
         assign(socket,
           cash_given: nil,
           cash_input: value,
           cash_invalid: String.trim(value) != ""
         )}
    end
  end

  def handle_event("bill", %{"amount" => amount}, socket) do
    case Integer.parse(amount) do
      {amount, ""} when amount >= 0 ->
        {:noreply,
         assign(socket, cash_given: amount, cash_input: Money.input(amount), cash_invalid: false)}

      _error ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "confirm",
        %{"cart" => cart_id},
        %{assigns: %{screen: :payment, cart: %{id: cart_id, items: [_ | _]}}} = socket
      ) do
    %{current_staff: staff, cart: cart, method: method, cash_given: cash_given} = socket.assigns
    staff = Identity.fresh_staff(staff)

    params = %{
      "fulfillment_type" => cart.fulfillment_type || "dine_in",
      "method" => method,
      "cash_given" => if(method == "cash", do: cash_given)
    }

    result =
      if cash_blocked?(socket.assigns),
        do: {:error, :invalid_checkout},
        else: Pos.checkout(staff, cart, params)

    case result do
      {:ok, order} ->
        finish_sale(socket, staff, order, change(order, socket.assigns))

      {:error, :cart, :cart_already_ordered} ->
        case Pos.completed_sale(staff, cart.branch_id, cart.id) do
          {:ok, order, change} ->
            finish_sale(socket, staff, order, change)

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, save_error(:cart_already_ordered))}
        end

      {:error, _step, reason} ->
        {:noreply, put_flash(socket, :error, save_error(reason))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, save_error(reason))}
    end
  end

  def handle_event("confirm", _params, socket), do: {:noreply, socket}

  def handle_event("recover_sale", %{"cart" => cart_id}, socket) do
    %{current_staff: staff, current_branch: branch, screen: screen} = socket.assigns

    with true <- screen in [:sale, :payment],
         {:ok, order, change} <-
           Pos.completed_sale(Identity.fresh_staff(staff), branch.id, cart_id) do
      {:noreply, socket} = finish_sale(socket, staff, order, change)
      {:reply, %{recovered: true}, socket}
    else
      _other -> {:reply, %{recovered: screen == :done}, socket}
    end
  end

  def handle_event("hand_out", %{"id" => id}, socket) do
    %{current_staff: staff, current_branch: branch} = socket.assigns
    staff = Identity.fresh_staff(staff)

    socket =
      case Pos.hand_out(staff, branch.id, id) do
        {:ok, _order} -> socket
        error -> put_flash(socket, :error, StatusErrors.message(error))
      end

    {:noreply, assign(socket, ready: Pos.ready(branch.id))}
  end

  @impl true
  def handle_info({Orders, _event, _order}, socket),
    do: {:noreply, assign(socket, ready: Pos.ready(socket.assigns.current_branch.id))}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp finish_sale(socket, staff, order, change) do
    {:ok, cart} = Pos.cart(staff, socket.assigns.current_branch.id)

    {:noreply,
     socket
     |> assign(screen: :done, done: %{order: order, change: change})
     |> assign_cart(cart)}
  end

  defp add(socket, product_id, selection) do
    case Carts.add_item(socket.assigns.cart.id, product_id, 1, selection) do
      {:ok, _item, cart} ->
        {:noreply, assign_cart(socket, cart)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Product is unavailable"))}
    end
  end

  defp cart_result({:ok, _status, cart}, socket), do: {:noreply, assign_cart(socket, cart)}
  defp cart_result(_error, socket), do: {:noreply, socket}

  defp assign_cart(socket, %{fulfillment_type: nil} = cart) do
    case Oms.update_cart_context(cart.id, %{fulfillment_type: "dine_in", client_id: nil}) do
      {:ok, cart} -> assign(socket, cart: cart)
      _error -> assign(socket, cart: cart)
    end
  end

  defp assign_cart(socket, cart), do: assign(socket, cart: cart)

  defp selection(cart, key) do
    case Enum.find(cart.items, &(Map.get(&1, :key) == key)) do
      %{modifiers: modifiers} -> Enum.map(modifiers, &%{"id" => &1.id, "quantity" => &1.quantity})
      _missing -> nil
    end
  end

  defp change(%Order{total_amount: total}, %{method: "cash", cash_given: given}),
    do: Pos.change(total, given)

  defp change(_order, _assigns), do: nil

  defp save_error(%Ecto.Changeset{}), do: gettext("Validation error")
  defp save_error(reason), do: SaveErrors.message(reason)

  defp cash_blocked?(assigns),
    do:
      assigns.method == "cash" and
        (assigns.cash_invalid or
           (is_integer(assigns.cash_given) and
              is_nil(Pos.change(assigns.cart.total_amount, assigns.cash_given))))

  defp products(categories, category_id, query) do
    query = query |> String.trim() |> String.downcase()

    categories
    |> Enum.filter(&(is_nil(category_id) or &1.id == category_id))
    |> Enum.flat_map(fn category ->
      Enum.map(category.products || [], &{category.id, &1})
    end)
    |> Enum.filter(fn {_category_id, product} ->
      query == "" or String.contains?(String.downcase(product.name), query)
    end)
  end

  defp bills(total) do
    [total | Enum.map([10_000, 50_000, 100_000, 200_000, 500_000], &(div(total, &1) * &1 + &1))]
    |> Enum.uniq()
    |> Enum.take(4)
  end

  defp key(item), do: Map.get(item, :key, item.product_id)

  def staff_page_header(assigns), do: ~H""

  @impl true
  def render(assigns) do
    ~H"""
    <div id="pos" phx-hook="WorkspaceFullscreen" class="flex min-h-0 min-w-0 flex-col select-none">
      <span
        id="pos-sale-recovery"
        hidden
        phx-hook="PosSaleRecovery"
        data-scope={"#{@current_staff.id}:#{@current_branch.id}"}
        data-done={to_string(@screen == :done)}
      />
      <header class="flex shrink-0 flex-wrap items-center gap-2 border-b border-base-300 bg-base-100 p-2 sm:px-4">
        <div class="mr-auto min-w-0">
          <h2 class="pos-workspace-title text-lg font-semibold">{gettext("POS")}</h2>
          <p class="truncate text-xs text-base-content/60">{@current_branch.name}</p>
        </div>
        <div class="staff-control-group">
          <.button
            id="pos-tab-sale"
            type="button"
            variant={if(@screen != :handout, do: "primary", else: "outline")}
            phx-click="screen"
            phx-value-to="sale"
            class="staff-button-sm staff-control-group-item"
          >
            {gettext("Sale")}
          </.button>
          <.button
            id="pos-tab-handout"
            type="button"
            variant={if(@screen == :handout, do: "primary", else: "outline")}
            phx-click="screen"
            phx-value-to="handout"
            class="staff-button-sm staff-control-group-item"
          >
            {gettext("Hand out")}
            <span :if={@ready != []} class="staff-badge staff-badge-sm">{length(@ready)}</span>
          </.button>
        </div>
        <.button
          variant="outline"
          id="pos-fullscreen"
          type="button"
          class="staff-button-sm"
          data-fullscreen-toggle
          aria-label={gettext("Full screen")}
          aria-pressed="false"
          data-enter-label={gettext("Full screen")}
          data-exit-label={gettext("Exit full screen")}
        >
          <span class="pos-fullscreen-enter flex items-center gap-1">
            <.icon name="hero-arrows-pointing-out" class="size-4" />
            <span class="hidden sm:inline">{gettext("Full screen")}</span>
          </span>
          <span class="pos-fullscreen-exit flex items-center gap-1">
            <.icon name="hero-arrows-pointing-in" class="size-4" />
            <span class="hidden sm:inline">{gettext("Exit full screen")}</span>
          </span>
        </.button>
        <.button
          variant="outline"
          navigate={~p"/staff/b/#{@current_branch}/orders"}
          class="staff-button-sm"
          aria-label={gettext("Exit")}
        >
          <.icon name="hero-arrow-left-on-rectangle" class="size-4" />
          <span class="hidden sm:inline">{gettext("Exit")}</span>
        </.button>
      </header>
      <div :if={@screen == :sale} class="flex min-h-0 flex-1">
        <aside class="w-44 shrink-0 space-y-1 overflow-y-auto border-r border-base-300 bg-base-100 p-2">
          <.button
            type="button"
            variant={if(is_nil(@category_id), do: "primary", else: "outline")}
            phx-click="category"
            phx-value-id=""
            class="w-full justify-start"
          >
            {gettext("All")}
          </.button>
          <.button
            :for={category <- @categories}
            type="button"
            variant={if(@category_id == category.id, do: "primary", else: "outline")}
            id={"pos-category-#{category.id}"}
            phx-click="category"
            phx-value-id={category.id}
            class="w-full h-auto min-h-12 justify-start text-left"
          >
            {category.name}
          </.button>
        </aside>

        <section class="relative flex min-h-0 min-w-0 flex-1 flex-col">
          <form id="pos-search-form" phx-change="search" phx-submit="search" class="p-2 sm:p-3">
            <.search_group>
              <input
                id="pos-search"
                name="query"
                value={@query}
                placeholder={gettext("Search products by name...")}
                autocomplete="off"
                phx-debounce="150"
                class="staff-input w-full sm:staff-input-lg"
              />
            </.search_group>
          </form>
          <div class="grid min-h-0 flex-1 auto-rows-min grid-cols-2 gap-2 overflow-y-auto p-3 pt-0 md:grid-cols-3 xl:grid-cols-4">
            <button
              :for={{category_id, product} <- products(@categories, @category_id, @query)}
              id={"pos-product-#{category_id}-#{product.id}"}
              phx-click="add"
              phx-value-id={product.id}
              class="flex min-h-24 flex-col justify-between rounded-box border border-base-300 bg-base-100 p-3 text-left active:scale-[0.98]"
            >
              <span class="line-clamp-2 font-medium leading-snug">{product.name}</span>
              <span class="font-mono text-lg font-bold">{Money.format(product.price)}</span>
            </button>
          </div>

          <dialog
            :if={@picker}
            id="pos-modifier-dialog"
            role="dialog"
            aria-modal="true"
            aria-labelledby="pos-modifier-title"
            phx-hook="FoundationDialog"
            phx-mounted={JS.ignore_attributes("open")}
            class="staff-dialog place-items-end p-0 sm:place-items-center sm:p-4"
          >
            <form
              id="pos-modifiers"
              phx-submit="pick"
              class="max-h-[85dvh] w-full max-w-lg space-y-4 overflow-auto rounded-t-box border border-base-300 bg-base-100 p-4 shadow-xl sm:rounded-box"
            >
              <h2 id="pos-modifier-title" class="text-lg font-semibold">{gettext("Modifiers")}</h2>
              <fieldset :for={group <- @picker.groups} class="space-y-2">
                <legend class="font-bold">
                  {group.name}
                  <span class="text-xs font-normal text-base-content/60">
                    {gettext("from %{min} to %{max}", min: group.min, max: group.max)}
                  </span>
                </legend>
                <input type="hidden" name={"modifiers[#{group.id}][]"} value="" />
                <div class="flex flex-wrap gap-2">
                  <label
                    :for={modifier <- group.modifiers}
                    class="staff-button staff-button-lg h-auto has-checked:staff-button-primary focus-within:outline-2 focus-within:outline-offset-2 focus-within:outline-primary"
                  >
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
                      class="sr-only"
                    />
                    {modifier.name}
                    <span :if={modifier.price > 0} class="font-mono text-sm">
                      +{Money.format(modifier.price)}
                    </span>
                  </label>
                </div>
              </fieldset>
              <p :if={@picker.error} role="alert" class="text-sm text-error">{@picker.error}</p>
              <div class="flex gap-2">
                <.button
                  variant="outline"
                  type="button"
                  data-dialog-dismiss
                  phx-click="close_picker"
                  class="staff-button-lg flex-1"
                >
                  {gettext("Cancel")}
                </.button>
                <.button
                  variant="primary"
                  type="submit"
                  phx-disable-with={gettext("Saving...")}
                  class="staff-button-lg flex-1"
                >{gettext("Add")}</.button>
              </div>
            </form>
          </dialog>
        </section>

        <div id="pos-cart-panel" class="flex min-h-0 min-w-0 flex-col">
          <form id="pos-promo" phx-submit="promo" class="flex gap-2 p-3">
            <input
              name="code"
              value={@cart.promo_code}
              placeholder={gettext("Promo code")}
              class="staff-input min-w-0 flex-1"
            />
            <.button type="submit" variant="outline">{gettext("Apply")}</.button>
            <.button
              :if={@cart.promo_code}
              variant="outline"
              type="button"
              phx-click="remove_promo"
            >{gettext("Remove")}</.button>
          </form>
          <.check cart={@cart} />
        </div>
      </div>

      <div
        :if={@screen == :payment}
        id="pos-payment"
        class="mx-auto min-h-0 w-full max-w-xl flex-1 space-y-6 overflow-y-auto p-6"
      >
        <p class="text-center text-base-content/60">{gettext("To pay")}</p>
        <p id="pos-total" class="text-center font-mono text-5xl font-black">
          {Money.format(@cart.total_amount)}
        </p>
        <div class="grid grid-cols-2 gap-2">
          <.button
            id="pos-method-cash"
            type="button"
            variant={if(@method == "cash", do: "primary", else: "outline")}
            phx-click="method"
            phx-value-method="cash"
            class="staff-button-lg h-20 text-xl"
          >
            <.icon name="hero-banknotes" class="size-6" /> {gettext("Cash")}
          </.button>
          <.button
            id="pos-method-card"
            type="button"
            variant={if(@method == "card", do: "primary", else: "outline")}
            phx-click="method"
            phx-value-method="card"
            class="staff-button-lg h-20 text-xl"
          >
            <.icon name="hero-credit-card" class="size-6" /> {gettext("Card")}
          </.button>
        </div>

        <div :if={@method == "cash"} class="space-y-3">
          <form id="pos-cash" phx-change="cash">
            <input
              id="pos-cash-input"
              name="cash"
              inputmode="decimal"
              value={@cash_input}
              aria-label={gettext("Received from the customer")}
              aria-invalid={cash_blocked?(assigns)}
              aria-describedby="pos-change"
              placeholder={gettext("Received from the customer")}
              autocomplete="off"
              class="staff-input staff-input-lg w-full text-center font-mono text-2xl"
            />
          </form>
          <div class="grid grid-cols-2 gap-2 sm:grid-cols-4">
            <.button
              :for={bill <- bills(@cart.total_amount)}
              type="submit"
              variant="outline"
              phx-click="bill"
              phx-value-amount={bill}
              class="staff-button-lg font-mono"
            >
              {Money.format(bill)}
            </.button>
          </div>
          <p
            :if={@cash_given || @cash_invalid}
            id="pos-change"
            role="status"
            class="text-center text-2xl"
          >
            <span :if={@cash_invalid} class="text-error">{gettext("Invalid amount")}</span>
            <%= if is_integer(@cash_given) do %>
              <%= case Pos.change(@cart.total_amount, @cash_given) do %>
                <% nil -> %>
                  <span class="text-error">{gettext("Not enough")}</span>
                <% change -> %>
                  {gettext("Change")} <b class="font-mono">{Money.format(change)}</b>
              <% end %>
            <% end %>
          </p>
        </div>

        <div class="grid grid-cols-3 gap-2">
          <.button
            type="submit"
            variant="outline"
            phx-click="screen"
            phx-value-to="sale"
            class="staff-button-lg"
          >
            {gettext("Back")}
          </.button>
          <.button
            type="submit"
            variant="outline"
            id="pos-confirm"
            phx-click="confirm"
            phx-value-cart={@cart.id}
            phx-disable-with={gettext("Saving...")}
            disabled={cash_blocked?(assigns)}
            class="staff-button-lg staff-button-success col-span-2"
          >
            {gettext("Paid")}
          </.button>
        </div>
      </div>

      <div
        :if={@screen == :done}
        id="pos-done"
        class="mx-auto flex min-h-0 max-w-xl flex-1 flex-col items-center justify-center-safe gap-4 overflow-y-auto p-6 text-center"
      >
        <.icon name="hero-check-circle" class="size-20 text-success" />
        <p class="text-base-content/60">{gettext("Order number")}</p>
        <p class="font-mono text-6xl font-black">{Order.short_number(@done.order)}</p>
        <p :if={@done.change} id="pos-done-change" class="text-2xl">
          {gettext("Change")} <b class="font-mono">{Money.format(@done.change)}</b>
        </p>
        <.button
          type="submit"
          variant="primary"
          id="pos-next"
          phx-click="screen"
          phx-value-to="sale"
          class="staff-button-lg w-64"
        >
          {gettext("Next order")}
        </.button>
      </div>

      <div :if={@screen == :handout} id="pos-handout" class="min-h-0 flex-1 overflow-y-auto p-4">
        <.empty_state :if={@ready == []} title={gettext("No ready orders")} />
        <div
          :if={@ready != []}
          class="mx-auto max-w-3xl overflow-hidden rounded-box border border-base-300 bg-base-100"
        >
          <table class="w-full" data-slot="table">
            <thead class="border-b border-base-300 text-left text-sm text-base-content/70">
              <tr>
                <th scope="col" class="px-3 py-2">{gettext("Order number")}</th>
                <th scope="col" class="px-3 py-2 text-right">
                  <span class="sr-only">{gettext("Actions")}</span>
                </th>
              </tr>
            </thead>
            <tbody class="divide-y divide-base-300">
              <tr :for={order <- @ready}>
                <td class="px-3 py-2 font-mono text-2xl font-bold">#{Order.short_number(order)}</td>
                <td class="px-3 py-2 text-right">
                  <.button
                    variant="primary"
                    id={"pos-ready-#{order.id}"}
                    type="button"
                    phx-click="hand_out"
                    phx-value-id={order.id}
                    phx-disable-with={gettext("Saving...")}
                    class="whitespace-nowrap"
                  >
                    {gettext("Hand out")} <span class="sr-only">#{Order.short_number(order)}</span>
                  </.button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <.confirm_dialog
        :if={@clear_check}
        id="pos-clear-check"
        title={gettext("Clear the check")}
        message={gettext("Clear the check?")}
        action={gettext("Clear the check")}
        role="alertdialog"
        cancel={gettext("Cancel")}
        stay_event="cancel_clear"
        action_event="clear"
      />
    </div>
    """
  end

  attr :cart, :map, required: true

  defp check(assigns) do
    ~H"""
    <aside
      id="pos-check"
      class="flex min-h-0 w-80 flex-1 flex-col overflow-y-auto border-l border-base-300 bg-base-100 xl:w-96"
    >
      <div class="staff-control-group m-3">
        <.button
          id="pos-type-dine_in"
          type="button"
          variant={if(@cart.fulfillment_type in [nil, "dine_in"], do: "primary", else: "outline")}
          phx-click="type"
          phx-value-type="dine_in"
          class="staff-control-group-item flex-1"
        >
          {gettext("Dine in")}
        </.button>
        <.button
          id="pos-type-pickup"
          type="button"
          variant={if(@cart.fulfillment_type == "pickup", do: "primary", else: "outline")}
          phx-click="type"
          phx-value-type="pickup"
          class="staff-control-group-item flex-1"
        >
          {gettext("Takeaway")}
        </.button>
      </div>

      <div class="min-h-0 flex-1 overflow-y-auto px-2 sm:px-3">
        <.empty_state :if={@cart.items == []} title={gettext("The check is empty")} class="py-5" />
        <table :if={@cart.items != []} class="w-full text-sm" data-slot="table">
          <thead class="border-b border-base-300 text-left text-xs text-base-content/70">
            <tr>
              <th scope="col" class="px-1 py-2">{gettext("Product")}</th>
              <th scope="col" class="px-1 py-2 text-center">{gettext("Quantity")}</th>
              <th scope="col" class="px-1 py-2 text-right">{gettext("Amount")}</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-base-300">
            <tr :for={item <- @cart.items} id={"pos-item-#{String.replace(key(item), ":", "-")}"}>
              <td class="px-1 py-2">
                <p class="break-words font-medium leading-snug">{item.name}</p>
                <p :if={item.modifiers != []} class="text-xs text-base-content/70">
                  {Enum.map_join(item.modifiers, ", ", & &1.name)}
                </p>
                <span
                  :if={Map.get(item, :gift, false)}
                  class="staff-badge staff-badge-sm staff-badge-accent"
                >{gettext("gift")}</span>
              </td>
              <td class="px-1 py-2">
                <div
                  class="flex items-center justify-center"
                  role="group"
                  aria-label={gettext("Quantity")}
                >
                  <.button
                    :if={!Map.get(item, :gift, false)}
                    variant="icon"
                    type="button"
                    phx-click="less"
                    phx-value-key={key(item)}
                    aria-label={gettext("Decrease quantity of %{name}", name: item.name)}
                    class="staff-button-sm"
                  >
                    <.icon name="hero-minus" class="size-4" />
                  </.button>
                  <span class="w-6 text-center font-mono font-bold">{item.quantity}</span>
                  <.button
                    :if={!Map.get(item, :gift, false)}
                    variant="icon"
                    type="button"
                    phx-click="more"
                    phx-value-key={key(item)}
                    aria-label={gettext("Increase quantity of %{name}", name: item.name)}
                    class="staff-button-sm"
                  >
                    <.icon name="hero-plus" class="size-4" />
                  </.button>
                </div>
              </td>
              <td class="whitespace-nowrap px-1 py-2 text-right font-mono">
                {Money.format(item.total_price)}
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div class="space-y-2 border-t border-base-300 p-3">
        <div class="flex items-baseline justify-between">
          <span class="text-base-content/60">{gettext("Total")}</span>
          <span id="pos-check-total" class="font-mono text-3xl font-black">
            {Money.format(@cart.total_amount)}
          </span>
        </div>
        <div class="flex gap-2">
          <.button
            type="submit"
            variant="outline"
            phx-click="request_clear"
            disabled={@cart.items == []}
            aria-label={gettext("Clear the check")}
            class="staff-button-lg"
          >
            <.icon name="hero-trash" class="size-5" />
          </.button>
          <.button
            type="submit"
            variant="primary"
            id="pos-pay"
            phx-click="pay"
            disabled={@cart.items == []}
            class="staff-button-lg flex-1"
          >
            {gettext("Pay")}
          </.button>
        </div>
      </div>
    </aside>
    """
  end
end
