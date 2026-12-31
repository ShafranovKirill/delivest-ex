defmodule DelivestWeb.Hooks.FeatureAccess do
  import Phoenix.LiveView
  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.Features
  alias DelivestWeb.Staff

  @views %{
    Staff.SegmentLive.Index => "segments",
    Staff.MarketingLive.Index => "marketing_policies",
    Staff.CourierLive.Index => "couriers",
    Staff.CourierLive.Board => "couriers",
    Staff.ProductLive.Bulk => "product_import",
    Staff.StockLive.Stocks => "stocks",
    Staff.PromotionLive.Promotions => "promotions",
    Staff.LoyaltyLive.Index => "loyalty",
    Staff.KitchenLive.Index => "kitchen",
    Staff.LogLive.Index => "event_log",
    Staff.DiagnosticsLive.Index => "event_log",
    Staff.AdvertisingLive.Index => "analytics_links",
    Staff.AnalyticsLive.Advertising => "yandex_costs"
  }

  def on_mount(:default, params, _session, socket) do
    feature = feature_for(socket.view, params, socket.assigns.live_action)

    case if(feature, do: require_feature(socket, feature), else: {:cont, socket}) do
      {:cont, socket} ->
        if connected?(socket),
          do: Phoenix.PubSub.subscribe(Delivest.PubSub, "features:changed")

        {:cont,
         socket
         |> Phoenix.Component.assign(:current_feature_gate, feature)
         |> Phoenix.Component.assign(:capability_revision, 0)
         |> attach_hook(:feature_access, :handle_event, fn _, _, socket ->
           case socket.assigns.current_feature_gate do
             nil -> {:cont, socket}
             current -> require_feature(socket, current)
           end
         end)
         |> attach_hook(:feature_access_params, :handle_params, fn params, _, socket ->
           current = feature_for(socket.view, params, socket.assigns.live_action)
           socket = Phoenix.Component.assign(socket, :current_feature_gate, current)
           if current, do: require_feature(socket, current), else: {:cont, socket}
         end)
         |> attach_hook(:feature_access_info, :handle_info, fn
           :features_changed, %{view: Staff.SettingsLive.Index} = socket ->
             {:halt, bump_navigation(socket)}

           :features_changed, %{view: Staff.DashboardLive.Index} = socket ->
             {:cont, bump_navigation(socket)}

           :features_changed, %{view: Staff.NetworkOperationsLive} = socket ->
             {:cont, bump_navigation(socket)}

           :features_changed, %{view: Staff.MarketingLive.Hub} = socket ->
             {:cont, bump_navigation(socket)}

           :features_changed, %{view: Staff.ProductLive.Operations} = socket ->
             {:cont, bump_navigation(socket)}

           :features_changed, %{view: Staff.OrderLive.Orders} = socket ->
             {:cont, bump_navigation(socket)}

           :features_changed, socket ->
             socket = bump_navigation(socket)

             case socket.assigns.current_feature_gate do
               nil ->
                 {:halt, socket}

               current ->
                 case require_feature(socket, current) do
                   {:halt, socket} ->
                     {:halt, socket}

                   {:cont, socket} ->
                     {:halt, socket}
                 end
             end

           _, socket ->
             {:cont, socket}
         end)}

      halted ->
        halted
    end
  end

  defp feature_for(Staff.StatisticsLive.Index, _params, action)
       when action in [:network_channels, :network_customers], do: "analytics_extended"

  defp feature_for(Staff.StatisticsLive.Index, _params, :network_funnel), do: "analytics_funnel"
  defp feature_for(Staff.StatisticsLive.Index, _params, :network_sources), do: "analytics_links"

  defp feature_for(Staff.StatisticsLive.Index, _params, :network_comparison),
    do: "analytics_franchise"

  defp feature_for(Staff.StatisticsLive.Index, params, :index)
       when not is_map_key(params, "branch_slug"),
       do: nil

  defp feature_for(Staff.AnalyticsLive.Advertising, _params, :index), do: nil

  defp feature_for(Staff.StatisticsLive.Index, %{"section" => section}, _) do
    case section do
      "funnel" -> "analytics_funnel"
      "channels" -> "analytics_extended"
      "customers" -> "analytics_extended"
      "comparison" -> "analytics_franchise"
      "sources" -> "analytics_links"
      _ -> "analytics_basic"
    end
  end

  defp feature_for(Staff.StatisticsLive.Index, _, _), do: "analytics_basic"
  defp feature_for(view, _, _), do: Map.get(@views, view)

  defp bump_navigation(socket) do
    socket
    |> Phoenix.Component.assign(:capability_revision, socket.assigns.capability_revision + 1)
    |> DelivestWeb.Hooks.StaffPath.prepare_navigation()
    |> refresh_marketing_links()
  end

  defp refresh_marketing_links(%{view: Staff.MarketingLive.Index} = socket),
    do: Staff.MarketingLive.Navigation.refresh_links(socket, :policies)

  defp refresh_marketing_links(%{view: Staff.MarketingLive.Bonuses} = socket),
    do: Staff.MarketingLive.Navigation.refresh_links(socket, :loyalty)

  defp refresh_marketing_links(%{view: Staff.AdvertisingLive.Index} = socket),
    do: Staff.MarketingLive.Navigation.refresh_links(socket, :links)

  defp refresh_marketing_links(%{view: Staff.StatisticsLive.Index} = socket),
    do: Staff.StatisticsLive.Index.assign_navigation_data(socket)

  defp refresh_marketing_links(socket), do: socket

  defp require_feature(socket, feature) do
    scope =
      if network_action?(socket.assigns.live_action) do
        :franchise
      else
        case socket.assigns[:current_branch] do
          %{id: id} -> {:branch, id}
          _ -> :franchise
        end
      end

    if Features.enabled?(feature, scope) do
      {:cont, socket}
    else
      {:halt,
       socket
       |> put_flash(:error, gettext("This capability is disabled"))
       |> redirect(
         to:
           if(network_action?(socket.assigns.live_action), do: "/staff", else: "/staff/dashboard")
       )}
    end
  end

  defp network_action?(action),
    do:
      action in [
        :network_summary,
        :network_comparison,
        :network_sales,
        :network_products,
        :network_categories,
        :network_orders,
        :network_cancellations,
        :network_channels,
        :network_sources,
        :network_funnel,
        :network_customers,
        :network_advertising
      ]
end
