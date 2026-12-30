defmodule DelivestWeb.StaffNav do
  use DelivestWeb, :html

  import Delivest.Identity.Acl

  alias Delivest.{Couriers, Features, Gateway, Identity, Segments}
  alias Delivest.Features.Registry
  alias Delivest.Oms.Kitchen

  def pages(staff, branch) do
    staff
    |> catalog(branch)
  end

  def active_setting(path) when is_binary(path) do
    cond do
      path == "/staff/settings" ->
        :settings

      path in ["/staff/settings/system", "/staff/settings/features"] ->
        :system

      path in ["/staff/settings/data-transfer", "/staff/settings/data-system"] ->
        :data_system

      String.contains?(path, "/integrations/routes") ->
        :integrations

      String.contains?(path, "/integrations") ->
        :integrations

      String.ends_with?(path, "/finance/payments") ->
        :branches

      String.contains?(path, "/delivery/zones") ->
        :branches

      String.contains?(path, "/delivery") ->
        :branches

      String.contains?(path, "/branches/") and String.ends_with?(path, "/hours") ->
        :branches

      String.contains?(path, "/branches/") and String.ends_with?(path, "/snapshot") ->
        :branches

      String.contains?(path, "/branches/") and String.contains?(path, "/edit") ->
        :branches

      path in ["/staff/branches", "/staff/branches/new"] ->
        :branches

      path == "/staff/franchise/snapshot" ->
        :data_system

      String.starts_with?(path, "/staff/franchise") ->
        :franchise

      String.starts_with?(path, "/staff/diagnostics") or String.starts_with?(path, "/staff/logs") ->
        :data_system

      String.contains?(path, "/loyalty") ->
        nil

      true ->
        nil
    end
  end

  def active_setting(_), do: nil

  def feature_name(key), do: elem(feature_description(key), 0)

  def feature_entry(key, staff), do: feature_entry(key, staff, catalog(staff, nil))

  def feature_entry(key, staff, pages) do
    {label, id} = feature_description(key)

    path =
      Enum.find_value(pages, fn entry -> if entry.id == id, do: entry.path end)

    path =
      case {key, Identity.can_view_franchise?(staff)} do
        {"analytics_basic", true} -> "/staff/network/sales"
        {"analytics_franchise", true} -> "/staff/network/comparison"
        {"analytics_funnel", true} -> "/staff/network/funnel"
        {"analytics_links", true} -> "/staff/network/sources"
        {"analytics_extended", true} -> "/staff/network/customers"
        {"yandex_costs", true} -> "/staff/network/advertising"
        _ -> path
      end

    %{label: label, path: path}
  end

  defp feature_description("segments"), do: {gettext("Segments"), :segments}
  defp feature_description("couriers"), do: {gettext("Own couriers"), :delivery_settings}
  defp feature_description("product_import"), do: {gettext("Product import"), :products}
  defp feature_description("event_log"), do: {gettext("Event log"), :logs}
  defp feature_description("analytics_basic"), do: {gettext("Sales statistics"), :statistics}
  defp feature_description("stocks"), do: {gettext("Banners"), :stocks}
  defp feature_description("promotions"), do: {gettext("Promotions"), :promotions}
  defp feature_description("loyalty"), do: {gettext("Loyalty"), :loyalty}
  defp feature_description("kitchen"), do: {gettext("Kitchen display"), :kitchen}
  defp feature_description("notifications"), do: {gettext("Notifications"), nil}

  defp feature_description("marketing_policies"),
    do: {gettext("Marketing policies"), :marketing_policies}

  defp feature_description("analytics_funnel"), do: {gettext("Sales funnel"), :statistics}
  defp feature_description("analytics_extended"), do: {gettext("Extended analytics"), :statistics}
  defp feature_description("analytics_franchise"), do: {gettext("Network analytics"), :statistics}
  defp feature_description("analytics_links"), do: {gettext("Advertising links"), :statistics}

  defp feature_description("yandex_ads"),
    do: {gettext("Yandex Direct and Metrika"), :integrations}

  defp feature_description("yandex_browser"),
    do: {gettext("Metrika: visits and funnel"), :integrations}

  defp feature_description("yandex_conversions"),
    do: {gettext("Send completed orders as offline conversions"), :integrations}

  defp feature_description("yandex_ecommerce"),
    do: {gettext("Send product events and server purchases"), :integrations}

  defp feature_description("yandex_feed"), do: {gettext("Product feeds"), :integrations}

  defp feature_description("yandex_costs"),
    do: {gettext("Advertising costs"), :analytics_advertising}

  def integration_entry(provider, staff, branch) do
    label = integration_label(provider)

    path =
      cond do
        not can?(staff, "integrations.read") ->
          nil

        provider in [:zvonok, :dadata, :yookassa, :yandex_eda, :yandex_ads] and
            can?(staff, "admin") ->
          "/staff/integrations/#{provider_slug(provider)}"

        provider in [:zvonok, :dadata, :yookassa, :yandex_eda, :yandex_ads] ->
          nil

        is_nil(branch) ->
          nil

        provider in [:frontpad, :iiko, :rkeeper, :vk_ads, :yandex_delivery, :ycart, :atol] ->
          "/staff/b/#{branch.slug}/integrations/#{provider_slug(provider)}"

        true ->
          nil
      end

    %{
      id: provider,
      label: label,
      path: path,
      scope:
        if(provider in [:zvonok, :dadata, :yookassa, :yandex_eda, :yandex_ads],
          do: :network,
          else: :branch
        )
    }
  end

  defp provider_slug(:yandex_eda), do: "yandex-eda"
  defp provider_slug(:yandex_ads), do: "yandex-ads"
  defp provider_slug(:vk_ads), do: "vk-ads"
  defp provider_slug(:yandex_delivery), do: "yandex-delivery"
  defp provider_slug(:atol), do: "fiscal"
  defp provider_slug(provider), do: Atom.to_string(provider)

  defp integration_label(:frontpad), do: gettext("Frontpad")
  defp integration_label(:iiko), do: gettext("iiko")
  defp integration_label(:rkeeper), do: gettext("r_keeper")
  defp integration_label(:zvonok), do: gettext("Phone sign-in")
  defp integration_label(:dadata), do: gettext("Address suggestions")
  defp integration_label(:yookassa), do: gettext("Online payment")
  defp integration_label(:yandex_eda), do: gettext("Yandex Eda")
  defp integration_label(:yandex_ads), do: gettext("Yandex Direct and Metrika")
  defp integration_label(:vk_ads), do: gettext("VK Реклама / Top.Mail.Ru")
  defp integration_label(:yandex_delivery), do: gettext("Yandex Delivery")
  defp integration_label(:ycart), do: gettext("Yandex Cart")
  defp integration_label(:atol), do: gettext("Fiscal receipts")
  defp integration_label(provider), do: provider |> Atom.to_string() |> String.replace("_", " ")

  def catalog(staff, branch) do
    features = navigation_features(branch)

    legacy =
      staff
      |> legacy_entries(branch, branch, features)
      |> Enum.flat_map(& &1.entries)
      |> Enum.flat_map(fn
        %{kind: :group, items: items} -> items
        item -> [item]
      end)

    frontpad =
      if branch && can?(staff, "integrations.read") do
        [
          setting(
            :frontpad,
            gettext("Frontpad"),
            "/staff/b/#{branch.slug}/integrations/frontpad",
            "hero-puzzle-piece",
            :branch,
            ["integrations.read"],
            ["фронтпад", "отправка заказов"]
          )
        ]
      else
        []
      end

    (settings_entries(staff, branch) ++
       frontpad ++
       menu_items(staff, branch) ++
       network_report_items(staff) ++ legacy)
    |> Enum.reject(&(is_nil(branch) and &1.id == :statistics))
    |> Enum.filter(&visible_capability?(&1, features))
    |> Enum.uniq_by(& &1.id)
  end

  def data_system_entries do
    [
      %{id: :events, path: ~p"/staff/logs", icon: "hero-clock", label: gettext("Event log")},
      %{
        id: :metrics,
        path: ~p"/staff/diagnostics",
        icon: "hero-chart-bar",
        label: gettext("Metrics")
      },
      %{
        id: :raw,
        path: ~p"/staff/logs/raw",
        icon: "hero-command-line",
        label: gettext("Raw logs")
      },
      %{
        id: :errors,
        path: ~p"/staff/logs/errors",
        icon: "hero-exclamation-triangle",
        label: gettext("Errors")
      }
    ]
    |> Enum.filter(fn _ -> Features.enabled?("event_log", :franchise) end)
  end

  def menu_items(staff, branch) do
    if branch do
      products =
        if can?(staff, "products.read") do
          [
            item(:products, "/staff/b/#{branch.slug}/products", "hero-cube", gettext("Products")),
            item(
              :stops,
              "/staff/b/#{branch.slug}/products/stops",
              "hero-no-symbol",
              gettext("Stop list")
            ),
            item(
              :modifiers,
              "/staff/b/#{branch.slug}/products/modifiers",
              "hero-adjustments-horizontal",
              gettext("Modifiers")
            ),
            item(:tags, "/staff/b/#{branch.slug}/products/tags", "hero-tag", gettext("Tags")),
            item(
              :collections,
              "/staff/b/#{branch.slug}/products/collections",
              "hero-squares-2x2",
              gettext("Collections")
            )
            |> Map.put(:pages, [:collections, :popular, :suggested])
          ]
          |> Enum.map(&%{&1 | read_permissions: ["products.read"]})
        else
          []
        end

      categories =
        if can?(staff, "categories.read") do
          [
            item(
              :categories,
              "/staff/b/#{branch.slug}/categories",
              "hero-rectangle-stack",
              gettext("Categories")
            )
            |> Map.put(:read_permissions, ["categories.read"])
          ]
        else
          []
        end

      (products ++ categories)
      |> Enum.map(&%{&1 | parent: :menu})
    else
      []
    end
  end

  def entries(staff, branch), do: entries(staff, branch, branch)

  def network_analytics_path?(path) when is_binary(path),
    do: path == "/staff/statistics" or String.starts_with?(path, "/staff/analytics/")

  def network_analytics_path?(_), do: false

  def network_report_path?(path) when is_binary(path),
    do: path == "/staff/network" or String.starts_with?(path, "/staff/network/")

  def network_report_path?(_), do: false

  def local_navigation_entries(assigns) do
    navigation_branch =
      if network_analytics_path?(assigns.current_path) or
           network_report_path?(assigns.current_path),
         do: nil,
         else: assigns.navigation_branch || assigns.branch

    navigation_branch = navigation_branch && Identity.prepare_branch_form(navigation_branch)

    items =
      if is_nil(assigns.items_override) do
        current_page = assigns.current_page

        entries = assigns[:prepared_entries] || entries(assigns.staff, navigation_branch)

        group =
          entries
          |> Enum.flat_map(& &1.entries)
          |> Enum.find(fn
            %{kind: :group, id: :marketing} when current_page == :marketing -> true
            %{kind: :group, items: items} -> Enum.any?(items, &(current_page in &1.pages))
            _ -> false
          end)

        items =
          cond do
            network_report_path?(assigns.current_path) ->
              if(group && group.id == :network_reports, do: group.items, else: [])

            not is_nil(active_setting(assigns.current_path)) ->
              []

            assigns.current_page == :categories or
                not is_nil(
                  DelivestWeb.Staff.ProductLive.ProductTags.section(assigns.current_path)
                ) ->
              menu_items(assigns.staff, navigation_branch)

            assigns.current_page == :marketing ->
              if(group && group.id == :marketing,
                do: group.items,
                else: marketing_entries(assigns.staff, navigation_branch)
              )

            not is_nil(group) and
                assigns.current_page in [
                  :orders,
                  :orders_new,
                  :pos,
                  :kitchen,
                  :deliveries,
                  :couriers,
                  :payments,
                  :receipts,
                  :clients,
                  :segments,
                  :marketing_policies,
                  :stocks,
                  :promotions,
                  :loyalty,
                  :advertising_links,
                  :marketing,
                  :employee,
                  :roles,
                  :statistics,
                  :network_sales,
                  :analytics_channels,
                  :analytics_sources,
                  :analytics_funnel,
                  :analytics_customers,
                  :analytics_comparison
                ] ->
              group.items

            true ->
              []
          end

        if group && items != [] && not network_report_path?(assigns.current_path) do
          Enum.map(items, &Map.put(&1, :title_group, group.label))
        else
          items
        end
      else
        assigns.items_override
      end

    entries =
      Enum.map(items, fn item ->
        %{
          id:
            assigns.id_prefix <>
              if(item.parent == :menu,
                do: "product-section-tab-#{item.id}",
                else: "section-nav-#{item.id}"
              ),
          path:
            DelivestWeb.StaffBranchPath.contextual_navigation_path(
              item.path,
              assigns.scope_branch,
              assigns.return_source
            ),
          label: item.label,
          icon: item.icon,
          active: active_local?(item, assigns.current_page, assigns.current_path),
          group: Map.get(item, :navigation_group),
          title_group: Map.get(item, :title_group)
        }
      end)

    entries
  end

  defp active_local?(%{page_type: :settings} = item, _page, path),
    do: active_setting(path) == item.id

  defp active_local?(%{parent: :menu} = item, page, path) do
    current = DelivestWeb.Staff.ProductLive.ProductTags.section(path)
    item.id == if(current == :bulk, do: :products, else: current || page)
  end

  defp active_local?(item, page, path),
    do: page in item.pages or (network_report_path?(path) and item.path == path)

  def back_target(staff, branch, path, scope_branch, return_source, prepared \\ nil)

  def back_target(staff, branch, path, scope_branch, return_source, prepared)
      when is_binary(path) do
    candidate =
      if active_setting(path) do
        settings = settings_entries(staff, scope_branch)
        parent_ids = setting_parents(active_setting(path), scope_branch)

        parents =
          for id <- parent_ids, item <- settings, item.id == id do
            if id == :branch_settings && scope_branch,
              do: %{item | label: scope_branch.name},
              else: item
          end

        List.last(breadcrumb_prefixes(settings, path)) ||
          parents
          |> Enum.reject(&(URI.parse(&1.path).path == path))
          |> List.last()
      else
        (prepared || entries(staff, branch))
        |> Enum.flat_map(& &1.entries)
        |> Enum.flat_map(fn
          %{kind: :group, items: items} -> items
          item -> [item]
        end)
        |> breadcrumb_prefixes(path)
        |> List.last()
      end

    if candidate && URI.parse(candidate.path).path != path do
      %{
        label: candidate.label,
        path:
          DelivestWeb.StaffBranchPath.contextual_navigation_path(
            candidate.path,
            scope_branch,
            return_source
          )
      }
    end
  end

  def back_target(_staff, _branch, _path, _scope_branch, _return_source, _prepared), do: nil

  defp setting_parents(:branches, nil), do: [:settings, :branches]
  defp setting_parents(:branches, _), do: [:settings, :branches, :branch_settings]
  defp setting_parents(:integrations, nil), do: [:settings, :franchise, :integrations]

  defp setting_parents(:integrations, _),
    do: [:settings, :branches, :branch_settings, :integrations]

  defp setting_parents(:data_system, _), do: [:settings, :system, :data_system]
  defp setting_parents(id, _), do: [:settings, id]

  defp breadcrumb_prefixes(items, path) do
    items
    |> Enum.filter(
      &(is_binary(&1[:path]) && String.starts_with?(path, URI.parse(&1.path).path <> "/"))
    )
    |> Enum.sort_by(&String.length(&1.path))
  end

  def entries(staff, branch, marketing_branch) do
    features = navigation_features(branch)
    raw = legacy_entries(staff, branch, marketing_branch, features)

    items =
      raw
      |> Enum.flat_map(& &1.entries)
      |> Enum.flat_map(fn
        %{kind: :group, items: children} -> children
        item -> [item]
      end)
      |> Enum.filter(&visible_capability?(&1, features))

    find = fn id -> Enum.find(items, &(&1.id == id)) end

    top = fn id, label, icon, children ->
      case Enum.reject(children, &is_nil/1) do
        [] ->
          nil

        [only] when id not in [:settings, :menu, :employees, :analytics] ->
          %{only | label: label, icon: icon, pages: only.pages}

        available ->
          %{kind: :group, id: id, label: label, icon: icon, items: available}
      end
    end

    main =
      [
        primary_label(find.(:dashboard), gettext("Overview")),
        top.(
          :orders,
          gettext("Orders"),
          "hero-shopping-bag",
          Enum.map([:orders, :orders_new, :pos, :kitchen], find)
        ),
        top.(
          :delivery,
          gettext("Delivery"),
          "hero-map",
          Enum.map([:deliveries, :couriers], find)
        ),
        top.(:menu, gettext("Menu"), "hero-book-open", Enum.map([:products, :categories], find)),
        top.(:customers, gettext("Clients"), "hero-users", Enum.map([:clients, :segments], find)),
        top.(
          :marketing,
          gettext("Marketing"),
          "hero-megaphone",
          Enum.map(
            [:marketing_policies, :stocks, :promotions, :loyalty, :advertising_links],
            find
          )
        ),
        top.(
          :finance,
          gettext("Finance"),
          "hero-banknotes",
          Enum.map([:payments, :receipts], find)
        ),
        top.(
          :employees,
          gettext("Employees"),
          "hero-user-group",
          Enum.map([:employee, :roles], find)
        ),
        if(branch,
          do:
            top.(
              :analytics,
              gettext("Analytics"),
              "hero-chart-bar",
              [find.(:statistics) | analytics_entries(staff, branch)]
            )
        ),
        network_report_group(staff)
      ]
      |> Enum.reject(&is_nil/1)

    [
      section(:main, nil, main),
      section(:settings, nil, Enum.reject([find.(:settings)], &is_nil/1))
    ]
    |> Enum.reject(&(&1.entries == []))
  end

  defp primary_label(nil, _label), do: nil
  defp primary_label(item, label), do: %{item | label: label}

  defp network_report_group(staff) do
    case network_report_items(staff) do
      [] ->
        nil

      items ->
        %{
          kind: :group,
          id: :network_reports,
          label: gettext("Network overview"),
          icon: "hero-globe-alt",
          items: items
        }
    end
  end

  def network_report_items(staff) do
    if Identity.can_view_franchise?(staff) do
      branch_ids = Enum.map(Identity.list_franchise_branches(), & &1.id)

      enabled =
        Features.enabled_branches_many(
          ~w(analytics_basic analytics_extended analytics_franchise analytics_links analytics_funnel promotions loyalty),
          branch_ids
        )

      [
        network_report(
          :network_summary,
          "",
          pgettext("sales statistics", "Summary"),
          gettext("Sales")
        ),
        network_report(
          :network_comparison,
          "comparison",
          gettext("Branch comparison"),
          gettext("Sales")
        ),
        network_report(:network_sales, "sales", gettext("Sales"), gettext("Sales")),
        network_report(:network_products, "products", gettext("Products"), gettext("Sales")),
        network_report(
          :network_categories,
          "categories",
          gettext("Categories"),
          gettext("Sales")
        ),
        network_report(:network_orders, "orders", gettext("Orders"), gettext("Sales")),
        network_report(
          :network_cancellations,
          "cancellations",
          gettext("Cancellations"),
          gettext("Sales")
        ),
        network_report(:network_money, "money", gettext("Money"), gettext("Finance")),
        network_report(:network_payments, "payments", gettext("Payments"), gettext("Finance")),
        network_report(:network_refunds, "refunds", gettext("Refunds"), gettext("Finance")),
        network_report(:network_receipts, "receipts", gettext("Receipts"), gettext("Finance")),
        network_report(:network_channels, "channels", gettext("Channels"), gettext("Audience")),
        network_report(:network_sources, "sources", gettext("Sources"), gettext("Audience")),
        network_report(:network_funnel, "funnel", gettext("Sales funnel"), gettext("Audience")),
        network_report(:network_customers, "customers", gettext("Buyers"), gettext("Audience")),
        network_report(:network_delivery, "delivery", gettext("Delivery"), gettext("Operations")),
        network_report(
          :network_promotions,
          "promotions",
          gettext("Promotions"),
          gettext("Operations")
        ),
        network_report(:network_loyalty, "loyalty", gettext("Loyalty"), gettext("Operations")),
        network_report(
          :network_advertising,
          "advertising",
          gettext("Advertising"),
          gettext("Operations")
        )
      ]
      |> Enum.filter(&network_report_feature?(&1, enabled))
    else
      []
    end
  end

  defp network_report(id, suffix, label, navigation_group) do
    path = if suffix == "", do: "/staff/network", else: "/staff/network/#{suffix}"

    item(id, path, "hero-chart-bar", label)
    |> Map.merge(%{
      parent: :network_reports,
      navigation_group: navigation_group,
      read_permissions: ["franchise.read"],
      switch_rule: :network
    })
  end

  defp network_report_feature?(%{id: id}, enabled) do
    case id do
      :network_comparison ->
        network_feature_enabled?(enabled, "analytics_franchise")

      :network_channels ->
        network_feature_enabled?(enabled, "analytics_extended")

      :network_sources ->
        network_feature_enabled?(enabled, "analytics_links")

      :network_funnel ->
        network_feature_enabled?(enabled, "analytics_funnel")

      :network_customers ->
        network_feature_enabled?(enabled, "analytics_extended")

      :network_advertising ->
        Features.enabled?("yandex_costs", :franchise)

      :network_promotions ->
        network_feature_enabled?(enabled, "promotions")

      :network_loyalty ->
        network_feature_enabled?(enabled, "loyalty")

      id
      when id in [
             :network_money,
             :network_payments,
             :network_refunds,
             :network_receipts,
             :network_delivery
           ] ->
        true

      _ ->
        network_feature_enabled?(enabled, "analytics_basic")
    end
  end

  defp network_feature_enabled?(enabled, key),
    do: MapSet.size(Map.get(enabled, key, MapSet.new())) > 0

  defp legacy_entries(staff, branch, marketing_branch, features) do
    marketing_features = if branch && branch == marketing_branch, do: features

    [
      section(:branch, branch && branch.name, branch_entries(staff, branch, features)),
      section(
        :network,
        gettext("Network"),
        common_entries(staff, marketing_branch, marketing_features) ++
          network_entries(staff, branch)
      )
    ]
    |> Enum.reject(&(&1.entries == []))
  end

  def settings_entries(staff, branch) do
    transfer_access? =
      can?(staff, "admin") or
        (can?(staff, "branches.read") and can?(staff, "branches.update") and
           has_available_branch?(staff))

    [
      setting(
        :settings,
        gettext("Settings"),
        "/staff/settings",
        "hero-cog-6-tooth",
        :network,
        [
          "franchise.update",
          "branches.read",
          "delivery.read",
          "orders.update",
          "finance.read",
          "promotions.read",
          "integrations.read",
          "logs.read"
        ]
      ),
      setting(
        :data_transfer,
        gettext("Data transfer"),
        setting_path(:data_transfer, branch),
        "hero-arrow-up-tray",
        :network,
        ["branches.update", "admin"]
      ),
      setting(
        :franchise,
        gettext("Network"),
        "/staff/franchise",
        "hero-building-storefront",
        :network,
        ["franchise.update"],
        [gettext("brand"), gettext("logo"), "бренд", "франшиза"]
      ),
      setting(:branches, gettext("Branches"), "/staff/branches", "hero-map-pin", :network, [
        "branches.read",
        "delivery.read",
        "orders.update",
        "finance.read",
        "integrations.read",
        "promotions.read"
      ]),
      setting(
        :branch_settings,
        gettext("Branch operation"),
        branch && "/staff/branches/#{branch.slug}/edit",
        "hero-building-storefront",
        :branch,
        ~w(branches.read delivery.read orders.update finance.read integrations.read promotions.read),
        [gettext("schedule"), "график", "часы работы"]
      ),
      setting(
        :delivery_settings,
        gettext("Delivery"),
        branch && "/staff/b/#{branch.slug}/delivery",
        "hero-map",
        :branch,
        ["delivery.read"],
        ["зоны", "зоны доставки"]
      ),
      setting(
        :checkout_sign_in,
        gettext("Customer sign-in"),
        "/staff/franchise/auth",
        "hero-user-circle",
        :network,
        ["franchise.update"],
        ["авторизация", "вход клиента", "гостевой заказ"]
      ),
      setting(
        :address_selection,
        gettext("Customer address selection"),
        setting_path(:address_selection, branch),
        "hero-map-pin",
        :branch,
        ["delivery.read"],
        ["карта", "ввод адреса"]
      ),
      setting(
        :payment_methods,
        gettext("Payment methods"),
        setting_path(:payment_methods, branch),
        "hero-credit-card",
        :branch,
        ["finance.read"],
        ["эквайринг", "способы оплаты"]
      ),
      setting(
        :integrations,
        gettext("Integrations"),
        if(branch, do: "/staff/b/#{branch.slug}/integrations", else: "/staff/integrations"),
        "hero-puzzle-piece",
        :mixed,
        ["integrations.read"]
      ),
      setting(
        :system,
        gettext("System"),
        setting_path(:system, branch),
        "hero-beaker",
        :mixed,
        ~w(franchise.update branches.read delivery.read integrations.read logs.read)
      ),
      setting(
        :features,
        gettext("Capabilities"),
        setting_path(:features, branch),
        "hero-adjustments-horizontal",
        :mixed,
        ["franchise.update", "branches.read", "delivery.read", "integrations.read", "logs.read"]
      ),
      setting(
        :data_system,
        gettext("Data and system"),
        setting_path(:data_system, branch),
        "hero-beaker",
        :network,
        if(can?(staff, "logs.read"), do: ["logs.read"], else: ["branches.update", "admin"]),
        ["диагностика"]
      ),
      setting(
        :site_snapshot,
        gettext("Branch snapshot"),
        branch && "/staff/branches/#{branch.slug}/edit/snapshot",
        "hero-archive-box-arrow-down",
        :branch,
        ["branches.update"],
        ["слепок витрины"]
      ),
      setting(
        :instance_backup,
        gettext("Franchise snapshot"),
        "/staff/franchise/snapshot",
        "hero-archive-box-arrow-down",
        :network,
        ["admin"],
        ["полный слепок", "резервная копия"]
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.filter(fn
      %{id: :branch_settings} ->
        DelivestWeb.Staff.BranchLive.Sections.overview_access?(staff)

      %{id: :site_snapshot} ->
        DelivestWeb.Staff.BranchLive.Sections.profile_access?(staff)

      %{id: :data_transfer} ->
        transfer_access?

      %{id: :data_system} ->
        can?(staff, "logs.read") or transfer_access?

      entry ->
        Enum.any?(entry.read_permissions, &can?(staff, &1))
    end)
  end

  defp setting(id, label, path, icon, scope, permissions, aliases \\ [])

  defp setting(_id, _label, nil, _icon, _scope, _permissions, _aliases), do: nil

  defp setting(id, label, path, icon, scope, permissions, aliases) do
    %{
      kind: :item,
      id: id,
      page: id,
      pages: [id],
      parent: :settings,
      page_type: :settings,
      scope: scope,
      path: path,
      route: fn selected_branch -> setting_path(id, selected_branch) end,
      icon: icon,
      label: label,
      read_permissions: permissions,
      edit_permissions: [],
      feature: nil,
      switch_rule: if(scope == :branch, do: :same_section, else: :network),
      aliases: aliases
    }
  end

  defp setting_path(:settings, _), do: "/staff/settings"
  defp setting_path(:checkout_sign_in, _), do: "/staff/franchise/auth"
  defp setting_path(:system, nil), do: "/staff/settings/system"
  defp setting_path(:system, branch), do: "/staff/settings/system?branch=#{branch.slug}"
  defp setting_path(:features, nil), do: "/staff/settings/features"
  defp setting_path(:features, branch), do: "/staff/settings/features?branch=#{branch.slug}"
  defp setting_path(:data_transfer, nil), do: "/staff/settings/data-transfer"

  defp setting_path(:data_transfer, branch),
    do: "/staff/settings/data-transfer?branch=#{branch.slug}"

  defp setting_path(:franchise, _), do: "/staff/franchise"
  defp setting_path(:branches, _), do: "/staff/branches"
  defp setting_path(:data_system, nil), do: "/staff/settings/data-system"
  defp setting_path(:data_system, branch), do: "/staff/settings/data-system?branch=#{branch.slug}"
  defp setting_path(:instance_backup, _), do: "/staff/franchise/snapshot"
  defp setting_path(:integrations, nil), do: "/staff/integrations"
  defp setting_path(:integrations, branch), do: "/staff/b/#{branch.slug}/integrations"
  defp setting_path(_id, nil), do: nil
  defp setting_path(:branch_settings, branch), do: "/staff/branches/#{branch.slug}/edit"
  defp setting_path(:delivery_settings, branch), do: "/staff/b/#{branch.slug}/delivery"
  defp setting_path(:address_selection, branch), do: "/staff/b/#{branch.slug}/delivery/address"
  defp setting_path(:payment_methods, branch), do: "/staff/b/#{branch.slug}/finance/payments"
  defp setting_path(:frontpad, branch), do: "/staff/b/#{branch.slug}/integrations/frontpad"
  defp setting_path(:site_snapshot, branch), do: "/staff/branches/#{branch.slug}/edit/snapshot"

  defp has_available_branch?(staff) do
    if Ecto.assoc_loaded?(staff.branches) do
      Enum.any?(staff.branches || [], &is_nil(&1.deleted_at))
    else
      staff |> Identity.list_branch_for_staff() |> Enum.any?()
    end
  end

  defp branch_entries(staff, branch, features) do
    [
      item(
        :dashboard,
        if(branch, do: ~p"/staff/b/#{branch}/dashboard", else: ~p"/staff/dashboard"),
        "hero-squares-2x2",
        gettext("Dashboard")
      ),
      group(:orders, "hero-shopping-bag", gettext("Orders"), [
        item(
          :orders_new,
          branch && ~p"/staff/b/#{branch}/orders/new",
          "hero-plus-circle",
          gettext("New Order")
        )
        |> allowed(staff, "orders.create"),
        item(
          :orders,
          branch && ~p"/staff/b/#{branch}/orders",
          "hero-queue-list",
          gettext("All orders")
        )
        |> allowed(staff, "orders.read"),
        item(
          :pos,
          branch && ~p"/staff/b/#{branch}/pos",
          "hero-calculator",
          gettext("POS")
        )
        |> allowed(staff, "pos.use")
        |> owned(branch, :pos),
        item(
          :kitchen,
          branch && ~p"/staff/b/#{branch}/kitchen",
          "hero-fire",
          gettext("Kitchen")
        )
        |> allowed(staff, "orders.cook")
        |> with_feature("kitchen")
        |> operating(branch, feature_enabled?(features, "kitchen")),
        item(
          :deliveries,
          branch && ~p"/staff/b/#{branch}/deliveries",
          "hero-map",
          gettext("Deliveries")
        )
        |> allowed(staff, "orders.deliver")
        |> with_feature("couriers")
        |> owned(branch, :couriers)
        |> courier_available(staff, branch, :own, feature_enabled?(features, "couriers")),
        item(
          :couriers,
          branch && ~p"/staff/b/#{branch}/couriers",
          "hero-user-circle",
          gettext("Couriers")
        )
        |> allowed(staff, "orders.update")
        |> with_feature("couriers")
        |> owned(branch, :couriers)
        |> courier_available(staff, branch, :dispatch, feature_enabled?(features, "couriers"))
      ]),
      group(:finance, "hero-banknotes", gettext("Finance"), [
        item(
          :payments,
          branch && ~p"/staff/b/#{branch}/finance/transactions",
          "hero-credit-card",
          gettext("Payments")
        )
        |> allowed(staff, "finance.read"),
        item(
          :receipts,
          branch && ~p"/staff/b/#{branch}/finance/receipts",
          "hero-document-text",
          gettext("Receipts")
        )
        |> allowed(staff, "orders.read")
      ]),
      group(:menu, "hero-book-open", gettext("Menu"), [
        item(
          :categories,
          branch && ~p"/staff/b/#{branch}/categories",
          "hero-rectangle-stack",
          gettext("Categories")
        )
        |> allowed(staff, "categories.read"),
        item(
          :products,
          branch && ~p"/staff/b/#{branch}/products",
          "hero-cube",
          gettext("Products")
        )
        |> covering([:tags, :collections, :suggested, :popular, :stops])
        |> allowed(staff, "products.read")
      ])
    ]
    |> compact_all()
  end

  defp common_entries(staff, branch, features) do
    [
      item(
        :statistics,
        if(branch, do: ~p"/staff/b/#{branch}/statistics", else: ~p"/staff/statistics"),
        "hero-chart-bar",
        gettext("Sales")
      )
      |> covering([:analytics_channels, :analytics_comparison])
      |> then(fn entry ->
        if branch do
          allowed(entry, staff, "statistics.read")
        else
          allowed(entry, staff, "franchise.read")
        end
      end)
      |> with_feature("analytics_basic"),
      group(
        :marketing,
        "hero-megaphone",
        gettext("Marketing"),
        marketing_entries(staff, branch, features)
      )
    ]
    |> compact_all()
  end

  defp analytics_entries(staff, branch) do
    if (not is_nil(branch) and can?(staff, "statistics.read")) or
         (is_nil(branch) && Identity.can_view_franchise?(staff)) do
      branch_ids =
        if(branch,
          do: [branch.id],
          else: Enum.map(Identity.list_franchise_branches(), & &1.id)
        )

      enabled =
        Features.enabled_branches_many(
          ~w(analytics_links analytics_funnel analytics_extended),
          branch_ids
        )

      available? = fn feature -> MapSet.size(Map.get(enabled, feature, MapSet.new())) > 0 end

      acquisition =
        cond do
          available?.("analytics_links") -> "sources"
          available?.("analytics_funnel") -> "funnel"
          is_nil(branch) and Features.enabled?("yandex_costs", :franchise) -> "advertising"
          true -> nil
        end

      acquisition_path =
        case {branch, acquisition} do
          {_, nil} -> nil
          {nil, section} -> "/staff/analytics/#{section}"
          {branch, section} -> "/staff/b/#{branch.slug}/analytics/#{section}"
        end

      buyers_path =
        if available?.("analytics_extended") do
          if branch,
            do: ~p"/staff/b/#{branch}/analytics/customers",
            else: ~p"/staff/analytics/customers"
        end

      [
        item(:analytics_acquisition, acquisition_path, "hero-megaphone", gettext("Acquisition"))
        |> covering([:analytics_sources, :analytics_funnel])
        |> allowed(staff, if(branch, do: "statistics.read", else: "franchise.read")),
        item(:analytics_customers, buyers_path, "hero-users", gettext("Buyers"))
        |> allowed(staff, if(branch, do: "statistics.read", else: "franchise.read"))
      ]
    else
      []
    end
  end

  defp marketing_entries(staff, branch, features \\ nil) do
    bonus_branches = Identity.list_branch_for_staff(staff, preload: :info)

    available_branches =
      if branch do
        [Enum.find(bonus_branches, &(&1.id == branch.id)) || Identity.prepare_branch_form(branch)]
      else
        bonus_branches
      end

    [
      item(
        :marketing_policies,
        global_marketing_path(:policies, branch),
        "hero-rectangle-stack",
        gettext("Marketing policies")
      )
      |> then(fn item ->
        if can?(staff, "marketing.read") and Features.enabled?("marketing_policies", :franchise),
          do: %{item | read_permissions: ["marketing.read"], feature: "marketing_policies"}
      end),
      item(:stocks, marketing_path(branch, "stocks"), "hero-photo", gettext("Banners"))
      |> allowed(staff, "stocks.read")
      |> with_feature("stocks")
      |> available_in(available_branches, fn _ -> true end),
      item(
        :promotions,
        marketing_path(branch, "promotions"),
        "hero-receipt-percent",
        gettext("Discounts & promo codes")
      )
      |> allowed(staff, "promotions.read")
      |> with_feature("promotions")
      |> available_in(available_branches, fn _ -> true end),
      item(:loyalty, global_marketing_path(:bonuses, branch), "hero-star", gettext("Bonuses"))
      |> with_feature("loyalty")
      |> then(fn item ->
        if can?(staff, "franchise.update") or
             Enum.any?(bonus_branches, fn branch ->
               Identity.authorize(staff, "promotions.read", branch.id) == :ok and
                 Gateway.own?(branch, :loyalty)
             end),
           do: %{item | aliases: ["бонусы"]}
      end),
      item(
        :advertising_links,
        marketing_path(branch, "links"),
        "hero-link",
        gettext("Advertising links")
      )
      |> allowed(staff, "statistics.read")
      |> with_feature("analytics_links")
      |> available_in(available_branches, fn branch ->
        if features,
          do: feature_enabled?(features, "analytics_links"),
          else: Features.enabled?("analytics_links", {:branch, branch.id})
      end)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp global_marketing_path(:policies, nil), do: ~p"/staff/marketing/policies"
  defp global_marketing_path(:bonuses, nil), do: ~p"/staff/marketing/bonuses"

  defp global_marketing_path(:policies, branch),
    do: ~p"/staff/marketing/policies?#{%{branch: branch.slug}}"

  defp global_marketing_path(:bonuses, branch),
    do: ~p"/staff/marketing/bonuses?#{%{branch: branch.slug}}"

  defp marketing_path(nil, section), do: ~p"/staff/marketing?#{%{section: section}}"
  defp marketing_path(branch, "stocks"), do: ~p"/staff/b/#{branch}/stocks"
  defp marketing_path(branch, "promotions"), do: ~p"/staff/b/#{branch}/promotions"
  defp marketing_path(branch, "loyalty"), do: ~p"/staff/b/#{branch}/loyalty"
  defp marketing_path(branch, "links"), do: ~p"/staff/b/#{branch}/advertising-links"

  defp available_in(nil, _branches, _filter), do: nil
  defp available_in(item, branches, filter), do: if(Enum.any?(branches, filter), do: item)

  defp network_entries(staff, branch) do
    [
      group(:customers, "hero-users", gettext("Clients"), [
        item(:clients, ~p"/staff/clients", "hero-users", gettext("Clients"))
        |> allowed(staff, "clients.read"),
        item(
          :segments,
          if(branch,
            do: ~p"/staff/segments?#{%{branch: branch.slug}}",
            else: ~p"/staff/segments"
          ),
          "hero-user-group",
          gettext("Segments")
        )
        |> allowed(staff, "segments.read")
        |> with_feature("segments")
        |> then(fn item -> if Segments.available?(staff), do: item end)
      ]),
      group(:people, "hero-user-group", gettext("Team"), [
        item(:employee, ~p"/staff/employee", "hero-user-group", gettext("Employees"))
        |> allowed(staff, "staff.read"),
        item(:roles, ~p"/staff/roles", "hero-shield-check", gettext("Roles and permissions"))
        |> allowed(staff, "roles.read")
        |> then(fn item -> item && %{item | aliases: ["права"]} end)
      ]),
      group(:diagnostics, "hero-beaker", gettext("Diagnostics"), [
        item(:logs, ~p"/staff/logs", "hero-document-magnifying-glass", gettext("Logs"))
        |> allowed(staff, "logs.read")
        |> with_feature("event_log"),
        item(:metrics, ~p"/staff/diagnostics", "hero-chart-bar", gettext("Metrics"))
        |> allowed(staff, "logs.read")
        |> with_feature("event_log")
      ]),
      item(:settings, ~p"/staff/settings", "hero-cog-6-tooth", gettext("Settings"))
      |> then(fn item ->
        if Enum.any?(
             ~w(franchise.update branches.read delivery.read orders.update finance.read promotions.read integrations.read logs.read),
             &can?(staff, &1)
           ),
           do: covering(item, [:branches, :integrations, :delivery])
      end)
    ]
    |> compact_all()
  end

  defp compact_all(entries), do: entries |> Enum.map(&compact/1) |> Enum.reject(&is_nil/1)

  defp compact(%{kind: :group, id: :marketing, items: items} = group) do
    case Enum.reject(items, &is_nil/1) do
      [] -> nil
      items -> %{group | items: items}
    end
  end

  defp compact(%{kind: :group, items: items} = group) do
    case Enum.reject(items, &is_nil/1) do
      [] -> nil
      [item] -> item
      items -> %{group | items: items}
    end
  end

  defp compact(entry), do: entry

  defp item(_page, nil, _icon, _label), do: nil

  defp item(page, path, icon, label),
    do: %{
      kind: :item,
      id: page,
      page: page,
      pages: [page],
      parent: nil,
      page_type: :page,
      scope: if(String.starts_with?(path, "/staff/b/"), do: :branch, else: :network),
      path: path,
      route: fn target_scope -> route_for(path, target_scope) end,
      icon: icon,
      label: label,
      read_permissions: [],
      edit_permissions: [],
      feature: nil,
      switch_rule: :same_section,
      aliases: []
    }

  defp covering(nil, _pages), do: nil
  defp covering(item, pages), do: %{item | pages: [item.page | pages]}

  defp section(id, label, entries), do: %{id: id, label: label, entries: entries}

  defp group(id, icon, label, items),
    do: %{kind: :group, id: id, icon: icon, label: label, items: items}

  defp owned(nil, _branch, _area), do: nil
  defp owned(item, nil, area), do: %{item | feature: {:gateway, area}}

  defp owned(item, branch, area),
    do: if(Gateway.own?(branch, area), do: %{item | feature: {:gateway, area}})

  defp courier_available(nil, _staff, _branch, _kind, _enabled?), do: nil
  defp courier_available(item, _staff, nil, _kind, _enabled?), do: item

  defp courier_available(item, staff, branch, kind, enabled?) do
    available? =
      enabled? or can?(staff, "admin") or
        case kind do
          :own ->
            Couriers.active_for_staff?(staff, branch.id) or
              Couriers.unsettled_for_staff?(staff, branch.id)

          :dispatch ->
            Couriers.active_any_in_branch?(branch.id) or
              Couriers.unsettled_any_in_branch?(branch.id)
        end

    if available?, do: item
  end

  defp operating(nil, _branch, _enabled?), do: nil
  defp operating(item, nil, _enabled?), do: item
  defp operating(item, branch, enabled?), do: if(Kitchen.working?(branch, enabled?), do: item)

  defp allowed(nil, _staff, _permission), do: nil

  defp allowed(item, staff, permission),
    do: if(can?(staff, permission), do: %{item | read_permissions: [permission]})

  defp with_feature(nil, _feature), do: nil
  defp with_feature(item, feature), do: %{item | feature: feature}

  defp navigation_features(branch) do
    scope = if branch, do: {:branch, branch.id}, else: :franchise
    Features.snapshots(Registry.features(), scope)
  end

  defp feature_enabled?(features, key), do: match?({:ok, _}, Map.get(features, key))

  defp visible_capability?(%{feature: feature}, features) when is_binary(feature),
    do: feature_enabled?(features, feature)

  defp visible_capability?(%{id: :frontpad}, _features),
    do: Delivest.Integrations.StaffAccess.allowed?(:frontpad)

  defp visible_capability?(_, _features), do: true

  defp route_for(path, nil) do
    case DelivestWeb.StaffBranchPath.transition(path, :network) do
      {:ok, %{path: target}} -> target
      _ -> nil
    end
  end

  defp route_for(path, branch) do
    case DelivestWeb.StaffBranchPath.transition(path, {:branch, branch.slug}) do
      {:ok, %{path: target}} -> target
      _ -> nil
    end
  end
end
