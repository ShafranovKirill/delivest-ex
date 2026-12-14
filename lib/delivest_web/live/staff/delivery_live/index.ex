defmodule DelivestWeb.Staff.DeliveryLive.Index do
  use DelivestWeb, :live_view

  on_mount {DelivestWeb.Hooks.Permission, "delivery.read"}

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: gettext("Delivery"))}

  defp back(branch), do: ~p"/staff/branches/#{branch.slug}/edit"

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      title={gettext("Delivery")}
      back={back(@current_branch)}
    />
    """
  end

  @impl true
  def render(assigns) do
    branch = assigns.current_branch

    sections = [
      {"delivery-address-card", gettext("Customer address selection"),
       gettext("Choose how customers enter their delivery address."),
       ~p"/staff/b/#{branch}/delivery/address"},
      {"delivery-zones-card", gettext("Delivery zones"),
       gettext("Delivery price, minimum order and zones on the map."),
       ~p"/staff/b/#{branch}/delivery/zones"},
      {"delivery-timing-card", gettext("Order timing"),
       gettext("Choose the customer delivery time and optional kitchen estimates."),
       ~p"/staff/branches/#{branch.slug}/edit/timing"},
      {"delivery-couriers-card", gettext("Branch couriers"),
       gettext("Who delivers the orders and when the courier search starts."),
       ~p"/staff/b/#{branch}/delivery/couriers"}
    ]

    assigns = assign(assigns, :sections, sections)

    ~H"""
    <.table id="delivery-directions" rows={@sections}>
      <:col :let={{id, title, _, path}} label={gettext("Settings")}>
        <.link id={id} navigate={path} class="font-medium">{title}</.link>
      </:col>
      <:col :let={{_, _, description, _}} label={gettext("Description")}>
        <span class="text-base-content/70">{description}</span>
      </:col>
    </.table>
    """
  end
end
