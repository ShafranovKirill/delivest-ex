defmodule DelivestWeb.Staff.IntegrationLive.YandexEdaMenu do
  use DelivestWeb, :html

  alias Delivest.Money
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :menu, :list, required: true
  attr :enabled, :boolean, required: true
  attr :can_edit, :boolean, required: true

  def menu(assigns) do
    ~H"""
    <section
      id="yandex-eda-menu"
      class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
    >
      <div>
        <h2 class="font-bold">{gettext("Menu in Yandex Eda")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext(
            "Every active product of the branch menu goes to Yandex. Turn off what should not be sold there or set its own price."
          )}
        </p>
      </div>

      <.table id="yandex-eda-menu-rows" rows={@menu} empty_title={gettext("The branch menu is empty")}>
        <:col :let={entry} label={gettext("Category")}>{entry.category.name}</:col>
        <:col :let={entry} label={gettext("Product")}>{entry.product.name}</:col>
        <:col :let={entry} label={gettext("Price")} numeric>
          <span class="tabular-nums">{OrderHelpers.money(entry.product.price)}</span>
        </:col>
        <:col :let={entry} label={gettext("Menu in Yandex Eda")}>
          <form
            id={"yandex-eda-product-#{entry.product.id}"}
            phx-change="product"
            class="flex items-center gap-3"
          >
            <input type="hidden" name="product_id" value={entry.product.id} />
            <input type="hidden" name="enabled" value="false" />
            <input
              type="checkbox"
              role="switch"
              aria-label={gettext("Enabled")}
              name="enabled"
              value="true"
              class="staff-switch staff-switch-sm"
              checked={entry.enabled}
              disabled={not @can_edit}
            />
            <input
              type="text"
              inputmode="decimal"
              name="price"
              value={entry.channel_product && Money.input(entry.channel_product.price)}
              placeholder={Money.input(entry.price)}
              phx-debounce="blur"
              class="staff-input staff-input-sm w-24 font-mono"
              aria-label={gettext("Price in Yandex Eda")}
              disabled={not @can_edit}
            />
          </form>
        </:col>
      </.table>

      <p :if={not @enabled and @menu != []} class="text-sm text-warning">
        {gettext("Orders from Yandex Eda are off for this branch, the menu is not sent.")}
      </p>
    </section>
    """
  end
end
