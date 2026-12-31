defmodule DelivestWeb.CommandSearch do
  use DelivestWeb, :verified_routes
  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.Oms.Order

  import Delivest.Identity.Acl

  alias Delivest.{Identity, Net}
  alias Delivest.Oms.Orders

  @limit 5
  @min_length 2

  def run(staff, branch, query, opts \\ []) do
    query = String.trim(query)

    case Identity.fresh_staff(staff) do
      nil ->
        []

      fresh ->
        branch = visible_branch(fresh, branch)
        navigation_branch = visible_branch(fresh, Keyword.get(opts, :navigation_branch, branch))
        results(fresh, branch, query, Keyword.put(opts, :navigation_branch, navigation_branch))
    end
  end

  defp visible_branch(_staff, nil), do: nil

  defp visible_branch(staff, branch) do
    if Identity.has_branch_access?(staff, branch.id), do: branch
  end

  defp results(staff, branch, query, opts) do
    [
      group(
        :pages,
        gettext("Pages"),
        pages(staff, Keyword.get(opts, :navigation_branch, branch), branch, query)
      ),
      group(:orders, gettext("Orders"), orders(staff, branch, query)),
      group(:clients, gettext("Clients"), clients(staff, query)),
      group(:products, gettext("Products"), products(staff, branch, query))
    ]
    |> Enum.reject(&(&1.items == []))
  end

  defp group(id, label, items), do: %{id: id, label: label, items: items}

  defp pages(staff, navigation_branch, branch, query) do
    features = DelivestWeb.StaffNav.feature_snapshots(navigation_branch)

    section_labels =
      staff
      |> DelivestWeb.StaffNav.entries(navigation_branch, navigation_branch, features)
      |> Enum.flat_map(& &1.entries)
      |> Enum.flat_map(fn
        %{kind: :group, label: label, items: items} ->
          Enum.map(items, &{&1.id, label})

        _ ->
          []
      end)
      |> Map.new()

    staff
    |> DelivestWeb.StaffNav.catalog(navigation_branch, features)
    |> Enum.filter(fn page -> Enum.any?([page.label | page.aliases], &matches?(&1, query)) end)
    |> Enum.map(fn page ->
      section =
        Map.get(section_labels, page.id) ||
          if(page.page_type == :settings, do: gettext("Settings"))

      hint =
        case {page.page_type, page.scope, branch} do
          {:settings, :branch, %{name: name}} -> join([section, name])
          {:settings, :network, _} -> join([section, gettext("Network")])
          _ -> section
        end

      item("page-#{page.page}", page.label, hint, page.icon, page.path)
    end)
  end

  defp orders(staff, branch, query) do
    if searchable?(query) and not is_nil(branch) and
         Identity.authorize(staff, "orders.read", branch.id) == :ok do
      %{branch_id: branch.id, search: query}
      |> Orders.list_latest_orders(@limit)
      |> Enum.map(&order_item(&1, branch))
    else
      []
    end
  end

  defp order_item(order, branch),
    do:
      item(
        "order-#{order.id}",
        gettext("Order #%{number}", number: Order.short_number(order)),
        order.client && join([order.client.name, order.client.phone]),
        "hero-shopping-bag",
        ~p"/staff/b/#{branch}/orders/#{order.id}"
      )

  defp clients(staff, query) do
    with true <- searchable?(query) and can?(staff, "clients.read"),
         clients when is_list(clients) <- Identity.search_clients(staff, query, @limit) do
      Enum.map(clients, &client_item/1)
    else
      _ -> []
    end
  end

  defp client_item(client),
    do:
      item(
        "client-#{client.id}",
        client.name || client.phone,
        client.name && client.phone,
        "hero-user",
        ~p"/staff/clients/#{client.id}"
      )

  defp products(staff, branch, query) do
    params = %{
      filters: [%{field: :name, op: :ilike_and, value: query}],
      page_size: @limit
    }

    with true <- searchable?(query) and not is_nil(branch) and can?(staff, "products.read"),
         {:ok, {products, _meta}} <- Net.list_staff_products_for_branch(staff, branch.id, params) do
      Enum.map(products, &product_item(&1, staff, branch))
    else
      _ -> []
    end
  end

  defp product_item(product, staff, branch),
    do:
      item(
        "product-#{product.id}",
        product.name,
        to_string(product.price),
        "hero-cube",
        product_path(product, staff, branch)
      )

  defp product_path(product, staff, branch) do
    if can?(staff, "products.update"),
      do: ~p"/staff/b/#{branch}/products/#{product.id}/edit",
      else: ~p"/staff/b/#{branch}/products?#{%{search: product.name}}"
  end

  defp item(id, label, hint, icon, path),
    do: %{id: id, label: label, hint: hint, icon: icon, path: path}

  defp searchable?(query), do: String.length(query) >= @min_length

  defp matches?(_label, ""), do: true

  defp matches?(label, query),
    do: String.contains?(String.downcase(label), String.downcase(query))

  defp join(parts), do: parts |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
end
