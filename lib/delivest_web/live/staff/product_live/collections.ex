defmodule DelivestWeb.Staff.ProductLive.Collections do
  use DelivestWeb, :live_view

  on_mount {DelivestWeb.Hooks.Permission, "products.read"}

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: gettext("Collections"))}

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="collections-toolbar" title={gettext("Collections")} />
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :collections, [
        %{
          id: "collections-popular",
          label: gettext("Popular products"),
          description:
            gettext(
              "Build a popular selection manually or from sales over the last 30 days. Choose where customers see it."
            ),
          icon: "hero-fire",
          path: ~p"/staff/b/#{assigns.current_branch}/menu/popular"
        },
        %{
          id: "collections-suggested",
          label: gettext("Recommended"),
          description: gettext("Choose products to recommend to customers."),
          icon: "hero-sparkles",
          path: ~p"/staff/b/#{assigns.current_branch}/products/suggested"
        }
      ])

    ~H"""
    <section id="collections-overview">
      <.table id="collections" rows={@collections} row_id={& &1.id}>
        <:col :let={collection} label={gettext("Collections")}>
          <.link navigate={collection.path} class="inline-flex items-center gap-2">
            <.icon name={collection.icon} class="size-4 shrink-0" />
            {collection.label}
          </.link>
        </:col>
        <:col :let={collection} label={gettext("Description")}>
          <span class="staff-muted">{collection.description}</span>
        </:col>
      </.table>
    </section>
    """
  end
end
