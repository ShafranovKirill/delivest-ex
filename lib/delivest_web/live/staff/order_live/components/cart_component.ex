defmodule DelivestWeb.Staff.OrderLive.Components.CartComponent do
  use DelivestWeb, :html

  use Gettext, backend: DelivestWeb.Gettext

  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  alias DelivestWeb.Staff.PromotionLive.ReasonText

  attr :cart, :map, required: true
  attr :out_of_stock, :boolean, default: false
  attr :id, :string, default: "cart"

  def render_items(assigns) do
    ~H"""
    <.empty_state
      :if={@cart.items == []}
      icon="hero-shopping-cart"
      title={gettext("Cart is empty")}
      class="h-24"
    />

    <div :if={@cart.items != []}>
      <div class="flex justify-between items-center gap-2 mb-2">
        <span class="flex items-center gap-2 text-base font-semibold tracking-tight">
          <.icon name="hero-shopping-bag" class="size-5 text-base-content/65" />
          {gettext("Items in Cart")}
          <span class="rounded-full bg-base-200 px-2 py-0.5 text-xs tabular-nums">{@cart.total_quantity}</span>
        </span>
        <button
          type="button"
          phx-click="detach_cart"
          class="staff-button staff-button-ghost staff-button-xs text-base-content/60 hover:text-error"
        >
          <.icon name="hero-trash" class="size-3.5 mr-1" />
          {gettext("Clear Cart")}
        </button>
      </div>

      <table
        id={"#{@id}-items"}
        class="staff-table staff-table-xs w-full"
        aria-label={gettext("Items in Cart")}
      >
        <thead class="sr-only">
          <tr>
            <th scope="col">{gettext("Products")}</th>
            <th scope="col" class="text-center">{gettext("Quantity")}</th>
            <th scope="col" class="text-right">{gettext("Total")}</th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={item <- @cart.items}
            id={"#{@id}-item-#{item_key(item)}"}
            class={gift?(item) && "bg-success/10"}
          >
            <td class="min-w-0 break-words">
              <span class="font-medium text-sm">{item.name}</span>
              <span :if={gift?(item)} class="staff-badge staff-badge-success staff-badge-xs">
                <.icon name="hero-gift" class="size-3" /> {gettext("Gift")}
              </span>
              <p :if={Map.get(item, :modifiers, []) != []} class="mt-1 text-xs text-base-content/65">
                {Enum.map_join(item.modifiers, ", ", &modifier_label/1)}
              </p>
              <button
                :if={@out_of_stock and !gift?(item)}
                id={"#{@id}-out-of-stock-#{Map.get(item, :key, item.product_id)}"}
                type="button"
                phx-click="out_of_stock"
                phx-value-product-id={Map.get(item, :key, item.product_id)}
                title={gettext("Mark as unavailable and tell the client")}
                class="mt-1 inline-flex items-center gap-1 text-xs font-medium text-warning hover:underline"
              >
                <.icon name="hero-no-symbol" class="size-3.5" /> {gettext("Unavailable")}
              </button>
            </td>
            <td class="w-0 text-center tabular-nums">
              <span :if={gift?(item)}>{item.quantity}</span>
              <div
                :if={!gift?(item)}
                class="flex items-center justify-center rounded-lg border border-base-300 bg-base-100"
              >
                <button
                  type="button"
                  phx-click="remove_item"
                  phx-value-product-id={Map.get(item, :key, item.product_id)}
                  aria-label={gettext("Remove") <> " " <> item.name}
                  class="staff-button staff-button-xs staff-icon-button staff-button-ghost"
                ><.icon name="hero-minus" class="size-3" /></button>
                <span class="min-w-4 text-center font-medium">{item.quantity}</span>
                <button
                  type="button"
                  phx-click="add_item"
                  phx-value-product-id={Map.get(item, :key, item.product_id)}
                  aria-label={gettext("Add") <> " " <> item.name}
                  class="staff-button staff-button-xs staff-icon-button staff-button-ghost"
                ><.icon name="hero-plus" class="size-3" /></button>
              </div>
            </td>
            <td class="w-0 text-right whitespace-nowrap">
              <div class="flex items-center justify-end gap-1">
                <div>
                  <p class="font-semibold tabular-nums">
                    {OrderHelpers.money(item.total_price)}
                  </p>
                  <p :if={discounted?(item)} class="text-base-content/60 line-through">
                    {OrderHelpers.money(base_total(item))}
                  </p>
                </div>
                <button
                  :if={!gift?(item)}
                  type="button"
                  phx-click="delete_item"
                  phx-value-product-id={Map.get(item, :key, item.product_id)}
                  aria-label={gettext("Delete") <> " " <> item.name}
                  class="staff-button staff-button-xs staff-icon-button staff-button-ghost text-base-content/50 hover:text-error"
                ><.icon name="hero-trash" class="size-3.5" /></button>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :cart, :map, required: true

  def render_promo(assigns) do
    ~H"""
    <div :if={@cart.items != []} id={@id} class="space-y-2 empty:hidden">
      <.promo_picker
        :if={is_nil(@cart.promo_code)}
        id={@id}
        branch_id={@cart.branch_id}
        client_id={@cart.client_id}
      />

      <div
        :if={@cart.code}
        class={[
          "rounded-box border p-2.5 text-xs flex items-start gap-2",
          code_class(@cart.code.status)
        ]}
      >
        <.icon name="hero-ticket" class="size-4 shrink-0 mt-0.5" />
        <div class="flex-1 min-w-0">
          <p class="font-bold font-mono">{@cart.code.code}</p>
          <p :if={@cart.code.name}>{@cart.code.name}</p>
          <p :if={@cart.code.status == :rejected}>{ReasonText.rejected(@cart.code.reason)}</p>
          <p :if={@cart.code.status == :pending}>
            {Enum.map_join(@cart.code.reasons, "; ", &ReasonText.unmet/1)}
          </p>
        </div>
        <span
          :for={promotion <- @cart.promotions}
          :if={promotion.code == @cart.code.code and promotion.discount > 0}
          class="self-center whitespace-nowrap text-sm font-semibold tabular-nums"
        >
          −{OrderHelpers.money(promotion.discount)}
        </span>
        <button
          type="button"
          phx-click="remove_promo"
          aria-label={gettext("Remove")}
          class="staff-button staff-button-ghost staff-button-xs staff-icon-button"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <div
        :for={promotion <- @cart.promotions}
        :if={is_nil(promotion.code) and (is_nil(promotion.gift_choice) or promotion.discount > 0)}
        class="flex justify-between gap-2 rounded-lg bg-base-100 px-3 py-2 text-sm text-success"
      >
        <span class="truncate">
          <.icon name="hero-receipt-percent" class="size-3.5" /> {promotion.name}
        </span>
        <span :if={promotion.discount > 0} class="font-mono font-bold">−{OrderHelpers.money(
          promotion.discount
        )}</span>
      </div>

      <.gift_picker
        :for={promotion <- Enum.filter(@cart.promotions, & &1.gift_choice)}
        promotion={promotion}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :branch_id, :string, required: true
  attr :client_id, :any, required: true

  defp promo_picker(assigns) do
    assigns =
      assign(
        assigns,
        :options,
        Delivest.Promo.Codes.checkout_options(assigns.branch_id, assigns.client_id)
      )

    ~H"""
    <form
      :if={@options != []}
      id={"#{@id}-form"}
      phx-change="apply_promo"
      class="staff-combobox-field w-full rounded-xl border border-base-300 bg-base-100 p-3"
    >
      <label for={"#{@id}-code"} class="mb-2 flex items-center gap-2 text-sm font-semibold"><.icon
        name="hero-ticket"
        class="size-4"
      />{gettext("Promo code")}</label>
      <select
        id={"#{@id}-code"}
        name="promo[code]"
        aria-label={gettext("Choose a promo code")}
        class="staff-select w-full"
      >
        <option value="" disabled selected>{gettext("Choose a promo code")}</option>
        {Phoenix.HTML.Form.options_for_select(@options, nil)}
      </select>
      <div
        id={"#{@id}-picker-#{@client_id || "guest"}"}
        phx-hook="StaffSelectCombobox"
        phx-update="ignore"
        data-select={"#{@id}-code"}
        data-module={~p"/assets/js/shadcn_combobox.js"}
        data-label={gettext("Choose a promo code")}
        data-empty={gettext("Nothing found")}
      />
    </form>
    """
  end

  attr :promotion, :map, required: true

  defp gift_picker(assigns) do
    assigns = assign(assigns, :choice, assigns.promotion.gift_choice)

    ~H"""
    <form
      id={"gift-choice-#{@promotion.promotion_id}"}
      phx-submit="choose_gifts"
      class="space-y-2 rounded-xl border border-success/30 bg-base-100 p-3.5"
    >
      <input type="hidden" name="promotion_id" value={@promotion.promotion_id} />
      <fieldset class="min-w-0 space-y-2">
        <legend class="mb-1 flex items-center gap-2 text-sm font-semibold">
          <span class="grid size-7 shrink-0 place-items-center rounded-lg bg-success/10 text-success"><.icon
            name="hero-gift"
            class="size-4"
          /></span>
          {@promotion.name}
        </legend>
        <p :if={!@choice.available} class="text-xs">{gettext("Not enough available gifts")}</p>
        <.input
          :if={@choice.available && @choice.required == 1}
          type="select"
          id={"gift-product-#{@promotion.promotion_id}"}
          name="products[]"
          value={List.first(@choice.selected)}
          options={Enum.map(@choice.options, &{&1.name, &1.product_id})}
          prompt={gettext("Choose a gift")}
          aria-label={gettext("Choose a gift")}
          required
        />
        <div :if={@choice.available && @choice.required > 1}>
          <p class="text-xs">{gettext("Select exactly %{count} gifts", count: @choice.required)}</p>
          <div class="max-h-36 overflow-y-auto">
            <label :for={option <- @choice.options} class="flex items-center gap-2 py-1">
              <input
                type="checkbox"
                name="products[]"
                value={option.product_id}
                checked={option.product_id in @choice.selected}
              />
              {option.name}
            </label>
          </div>
        </div>
      </fieldset>
      <button
        :if={@choice.available}
        type="submit"
        class="staff-button staff-button-sm staff-button-primary"
      >
        {gettext("Apply")}
      </button>
      <button
        :if={@choice.selected != []}
        type="button"
        phx-click="clear_gifts"
        phx-value-promotion_id={@promotion.promotion_id}
        class="staff-button staff-button-sm staff-button-ghost"
      >
        {gettext("Remove gift")}
      </button>
    </form>
    """
  end

  attr :cart, :map, required: true

  def render_summary(assigns) do
    ~H"""
    <div class="lg:hidden p-3 rounded-xl bg-base-100 border border-base-300">
      <div class="flex justify-between items-center mb-2 pb-2 border-b border-base-300">
        <span class="font-bold text-xs uppercase text-base-content/60">
          {gettext("Selected Items")} ({@cart.total_quantity})
        </span>
        <button
          type="button"
          phx-click="switch_tab"
          phx-value-tab="cart"
          class="staff-button staff-button-ghost staff-button-xs text-primary"
        >
          {gettext("Edit")}
        </button>
      </div>
      <div class="space-y-1.5 max-h-36 overflow-y-auto">
        <div :for={item <- @cart.items} class="flex justify-between text-xs">
          <span class="truncate pr-2">
            <.icon :if={gift?(item)} name="hero-gift" class="size-3.5 text-success" />
            {item.name} × {item.quantity}
          </span>
          <span class="font-mono font-bold shrink-0">{OrderHelpers.money(item.total_price)}</span>
        </div>
      </div>
    </div>
    """
  end

  defp modifier_label(%{name: name, quantity: quantity}) when quantity > 1,
    do: "#{name} × #{quantity}"

  defp modifier_label(%{name: name}), do: name

  defp gift?(item), do: Map.get(item, :gift, false)

  defp item_key(item), do: item |> Map.get(:key, item.product_id) |> String.replace(":", "-")

  defp base_total(item), do: Map.get(item, :base_total, item.total_price)

  defp discounted?(item), do: base_total(item) > item.total_price

  defp code_class(:applied), do: "border-success/40 bg-success/10 text-success"
  defp code_class(:pending), do: "border-warning/40 bg-warning/10"
  defp code_class(:rejected), do: "border-error/40 bg-error/10 text-error"
end
