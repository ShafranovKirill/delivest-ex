defmodule DelivestWeb.Staff.IntegrationLive.Frontpad.CatalogComponents do
  use DelivestWeb, :html

  alias DelivestWeb.Staff.Formatters

  attr :issues, :list, required: true
  attr :branch, :map, required: true
  attr :can_accept_price, :boolean, required: true
  attr :accepting_price, :string, default: nil
  attr :shared_products, :any, required: true

  def check_results(assigns) do
    assigns =
      assign(assigns,
        missing: issues_of(assigns.issues, :missing_in_crm),
        mismatched: issues_of(assigns.issues, :price_mismatch),
        unlinked: issues_of(assigns.issues, :missing_crm_id)
      )

    ~H"""
    <div id="frontpad-check" class="space-y-4">
      <div
        :if={@missing == [] and @mismatched == []}
        id="frontpad-check-ok"
        class="staff-alert staff-alert-success"
      >
        <.icon name="hero-check-circle" class="size-5" />
        <span>{gettext("All products with a CRM ID are found in Frontpad.")}</span>
      </div>

      <.issue_list
        :if={@missing != []}
        id="frontpad-missing"
        title={gettext("Not found in Frontpad")}
        hint={gettext("Orders with these products will not reach Frontpad.")}
        issues={@missing}
        branch={@branch}
        can_accept_price={@can_accept_price}
        accepting_price={@accepting_price}
        shared_products={@shared_products}
      />

      <.issue_list
        :if={@mismatched != []}
        id="frontpad-price-mismatch"
        title={gettext("Price differs")}
        issues={@mismatched}
        branch={@branch}
        can_accept_price={@can_accept_price}
        accepting_price={@accepting_price}
        shared_products={@shared_products}
      />

      <.issue_list
        :if={@unlinked != []}
        id="frontpad-unlinked"
        title={gettext("No CRM ID")}
        hint={gettext("These products are not linked to Frontpad.")}
        issues={@unlinked}
        branch={@branch}
        can_accept_price={@can_accept_price}
        accepting_price={@accepting_price}
        shared_products={@shared_products}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :hint, :string, default: nil
  attr :issues, :list, required: true
  attr :branch, :map, required: true
  attr :can_accept_price, :boolean, required: true
  attr :accepting_price, :string, default: nil
  attr :shared_products, :any, required: true

  defp issue_list(assigns) do
    ~H"""
    <section id={@id} class="staff-card bg-base-100 border border-base-300">
      <div class="staff-card-body gap-3 p-4 sm:p-6">
        <div>
          <h2 class="font-bold">{@title} ({length(@issues)})</h2>
          <p :if={@hint} class="text-sm text-base-content/60">{@hint}</p>
        </div>
        <.table id={"#{@id}-rows"} rows={@issues}>
          <:col :let={issue} label={gettext("Product")}>
            <.link
              navigate={~p"/staff/b/#{@branch}/products/#{issue.product_id}/edit"}
              class="staff-link staff-link-hover"
            >{issue.name}</.link>
          </:col>
          <:col :let={issue} label={gettext("CRM ID")}>{issue.external_id || "—"}</:col>
          <:col :let={issue} :if={@id == "frontpad-price-mismatch"} label={gettext("Price differs")}>
            <span id={"frontpad-price-#{issue.product_id}"} class="tabular-nums">
              {Formatters.money(issue.app_price)} → {Formatters.money(issue.crm_price)}
            </span>
          </:col>
          <:action :let={issue} :if={@id == "frontpad-price-mismatch" and @can_accept_price}>
            <div class="flex flex-wrap items-center gap-2">
              <span
                :if={MapSet.member?(@shared_products, issue.product_id)}
                class="text-xs text-warning"
              >
                {gettext("Shared product: price affects other branches")}
              </span>
              <.button
                variant="primary"
                id={"frontpad-accept-price-#{issue.product_id}"}
                type="button"
                class="staff-button-sm"
                phx-click="accept_price"
                phx-value-product_id={issue.product_id}
                disabled={
                  @accepting_price != nil or MapSet.member?(@shared_products, issue.product_id)
                }
              >
                {if @accepting_price == issue.product_id,
                  do: gettext("Loading..."),
                  else: gettext("Accept price from CRM")}
              </.button>
            </div>
          </:action>
        </.table>
      </div>
    </section>
    """
  end

  attr :products, :list, required: true
  attr :query, :string, required: true

  def crm_products(assigns) do
    ~H"""
    <div class="space-y-3">
      <form id="frontpad-search" phx-change="search" phx-submit="search">
        <.search_group>
          <input
            type="text"
            name="q"
            value={@query}
            placeholder={gettext("Search by name or CRM ID...")}
            class="staff-input w-full sm:max-w-sm"
            phx-debounce="300"
          />
        </.search_group>
      </form>

      <.table id="frontpad-products" rows={@products} empty_title={gettext("Nothing found")}>
        <:col :let={product} label={gettext("CRM ID")}>
          <span class="tabular-nums">{product["external_id"]}</span>
        </:col>
        <:col :let={product} label={gettext("Name")}>{product["name"]}</:col>
        <:col :let={product} label={gettext("Price")} numeric>
          <span class="tabular-nums">{Formatters.money(product["price"])}</span>
        </:col>
      </.table>
    </div>
    """
  end

  defp issues_of(issues, type), do: Enum.filter(issues, &(&1.type == type))
end
