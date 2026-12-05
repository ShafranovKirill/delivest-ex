defmodule DelivestWeb.Staff.DeliveryLive.ZoneFields do
  use DelivestWeb, :html

  alias Delivest.Money

  attr :form, Phoenix.HTML.Form, required: true
  attr :disabled, :boolean, default: false
  attr :stacked, :boolean, default: false

  def conditions(assigns) do
    ~H"""
    <div class={["grid gap-3", not @stacked && "sm:grid-cols-3"]}>
      <.input
        field={@form[:min_order]}
        type="text"
        inputmode="decimal"
        value={Money.input(@form[:min_order].value)}
        label={gettext("Minimum order, ₽")}
        placeholder="0"
        disabled={@disabled}
      />
      <.input
        field={@form[:price]}
        type="text"
        inputmode="decimal"
        value={Money.input(@form[:price].value)}
        label={gettext("Delivery price, ₽")}
        placeholder="0"
        disabled={@disabled}
      />
      <.input
        field={@form[:free_from]}
        type="text"
        inputmode="decimal"
        value={Money.input(@form[:free_from].value)}
        label={gettext("Free from, ₽")}
        disabled={@disabled}
      />
    </div>
    """
  end
end
