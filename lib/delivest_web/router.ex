defmodule DelivestWeb.Router do
  use DelivestWeb, :router

  import Phoenix.LiveDashboard.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {DelivestWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug DelivestWeb.Plugs.Locale
  end

  pipeline :staff_browser do
    plug :browser
    plug DelivestWeb.Plugs.FetchCurrentStaff
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug OpenApiSpex.Plug.PutApiSpec, module: DelivestWeb.OpenApi
  end

  pipeline :client_api do
    plug :api
    plug :fetch_cookies
    plug DelivestWeb.Plugs.EnsureSessionId
  end

  pipeline :client_identity do
    plug DelivestWeb.Plugs.FetchCurrentClient
  end

  pipeline :client_required do
    plug DelivestWeb.Plugs.RequireClient
  end

  pipeline :client_auth_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :client_auth, limit: 5, period: :timer.minutes(1)
  end

  pipeline :mobile_auth_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :mobile_auth, limit: 60, period: :timer.minutes(1)
  end

  pipeline :order_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :orders, limit: 10, period: :timer.minutes(1)
  end

  pipeline :cart_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :cart, limit: 300, period: :timer.minutes(1)
  end

  pipeline :analytics_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :analytics, limit: 60, period: :timer.minutes(1)
  end

  pipeline :geo_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :geo, limit: 120, period: :timer.minutes(1)
  end

  pipeline :promo_rate_limit do
    plug DelivestWeb.Plugs.RateLimit, bucket: :promo_codes, limit: 10, period: :timer.minutes(1)
  end

  pipeline :login_rate_limit do
    plug DelivestWeb.Plugs.RateLimit,
      bucket: :staff_login,
      limit: 10,
      period: :timer.minutes(1),
      format: :text
  end

  pipeline :health do
    plug :accepts, ["json"]
  end

  pipeline :advertising_redirect do
    plug :accepts, ["html"]
    plug :fetch_cookies
    plug :put_secure_browser_headers
  end

  scope "/", DelivestWeb do
    pipe_through :health

    get "/health", HealthController, :show
    get "/ready", HealthController, :ready
  end

  scope "/", DelivestWeb.Client do
    get "/.well-known/assetlinks.json", MobileLinksController, :asset_links
    get "/mobile/orders/:branch/:id", MobileLinksController, :order
    get "/mobile/campaign/:id", MobileLinksController, :campaign
  end

  scope "/r", DelivestWeb.Advertising do
    pipe_through :advertising_redirect
    get "/:token", RedirectController, :show
  end

  scope "/client/auth", DelivestWeb.Client.Auth do
    pipe_through :client_api

    post "/call/:id/complete", AuthController, :complete
    post "/call/:id/confirm", AuthController, :confirm_code
    post "/refresh", AuthController, :refresh

    scope "/" do
      pipe_through :client_auth_rate_limit

      post "/call", AuthController, :start
    end
  end

  scope "/client/mobile/auth", DelivestWeb.Client.Auth do
    pipe_through [:client_api, :mobile_auth_rate_limit]

    post "/call/:id/complete", AuthController, :mobile_complete
    post "/refresh", AuthController, :mobile_refresh
    post "/logout", AuthController, :mobile_logout
  end

  scope "/client/geo", DelivestWeb.Client.Geo do
    pipe_through [:api, :geo_rate_limit]

    get "/suggest", GeoController, :suggest
    get "/reverse", GeoController, :reverse
  end

  scope "/client", DelivestWeb.Client do
    pipe_through :client_api

    get "/capabilities", CapabilitiesController, :show
  end

  scope "/client/delivery", DelivestWeb.Client.Delivery do
    pipe_through [:api, :geo_rate_limit]

    get "/quote", DeliveryController, :quote
    get "/zones", DeliveryController, :zones
  end

  scope "/client/franchise", DelivestWeb.Client.Franchise do
    pipe_through :api

    get "/", FranchiseController, :show
    get "/documents/:kind", FranchiseController, :document
  end

  scope "/client/storefront/v1", DelivestWeb.Client.Storefront do
    pipe_through :api
    get "/bootstrap", BootstrapController, :show
    get "/manifest", BootstrapController, :manifest
    get "/sections/:section", SectionController, :show
  end

  scope "/client/session", DelivestWeb.Client.Session do
    pipe_through [:client_api, :client_identity]
    get "/bootstrap", BootstrapController, :show
  end

  scope "/client/mobile", DelivestWeb.Client do
    pipe_through [:client_api, :client_identity, :client_required, :mobile_auth_rate_limit]

    post "/campaigns/:id/open", MobileCampaignController, :open
    put "/devices/:installation_id", MobileDevicesController, :upsert
    delete "/devices/:installation_id", MobileDevicesController, :delete
  end

  scope "/client/mobile/account-deletion", DelivestWeb.Client.Auth do
    pipe_through [:client_api, :client_identity, :client_required, :mobile_auth_rate_limit]

    get "/", AuthController, :account_deletion_status
    post "/call", AuthController, :start_account_deletion
    post "/call/:id/confirm", AuthController, :confirm_account_deletion
    post "/call/:id/complete", AuthController, :complete_account_deletion
  end

  scope "/client", DelivestWeb.Client do
    pipe_through [:client_api, :client_identity, :client_required]

    get "/me", Profile.ProfileController, :show
    get "/payment-methods", PaymentMethodController, :index
    delete "/payment-methods/:id", PaymentMethodController, :delete
    get "/loyalty", Loyalty.LoyaltyController, :show
    post "/push", Push.PushController, :subscribe_client
    delete "/push", Push.PushController, :unsubscribe_client
    get "/orders", Order.OrderController, :index
    get "/notifications", Notifications.NotificationController, :index
    get "/notifications/consents", Notifications.NotificationController, :consents

    scope "/analytics", Analytics do
      pipe_through :analytics_rate_limit
      post "/source/claim", SourceController, :claim
    end

    put "/notifications/consents", Notifications.NotificationController, :update_consents
    post "/notifications/:id/dismiss", Notifications.NotificationController, :dismiss
    post "/notifications/:id/click", Notifications.NotificationController, :click

    scope "/addresses", Address do
      get "/", AddressController, :index
      post "/", AddressController, :create
      put "/:id", AddressController, :update
      delete "/:id", AddressController, :delete
    end
  end

  scope "/client", DelivestWeb.Client do
    pipe_through [:client_api, :client_identity]

    scope "/analytics", Analytics do
      pipe_through :analytics_rate_limit
      post "/events", EventController, :create
      post "/events/batch", BatchController, :create
    end

    scope "/branches", Branch do
      get "/", BranchController, :index
      post "/:id/select", BranchController, :select
      post "/slug/:slug/select", BranchController, :select_by_slug
      delete "/active", BranchController, :clear_active
    end

    scope "/cart", Cart do
      pipe_through :cart_rate_limit

      get "/", CartController, :show
      post "/:cart_id/preview", CartController, :preview
      post "/:cart_id/items/:product_id", CartController, :add_item
      put "/:cart_id/items/:product_id", CartController, :replace_item
      delete "/:cart_id/items/:product_id", CartController, :remove_item
      delete "/:cart_id/clear", CartController, :clear
      post "/:cart_id/repeat/:order_id", CartController, :repeat
      put "/:cart_id/promotions/:promotion_id/gifts", CartController, :choose_promotion_gifts
      put "/:cart_id/context", CartController, :update_context
      delete "/:cart_id/promo_code", CartController, :remove_promo_code

      scope "/" do
        pipe_through :promo_rate_limit

        post "/:cart_id/promo_code", CartController, :apply_promo_code
      end
    end

    get "/socket_token", Socket.SocketController, :token
    get "/push/key", Push.PushController, :key
    post "/orders/:order_id/push", Push.PushController, :subscribe

    scope "/orders", Order do
      get "/active", OrderController, :active
      get "/recovery", OrderController, :recovery
      get "/:id", OrderController, :show
      post "/:id/cancel", OrderController, :cancel
      post "/:id/pay", OrderController, :pay

      scope "/" do
        pipe_through :order_rate_limit

        post "/", OrderController, :create
      end
    end

    get "/:branch_id/stocks", Stock.StockController, :index
    get "/:branch_id/promotions", Promotion.PromotionController, :index
    get "/branches/:branch_id/menu", Menu.MenuController, :index
    get "/branches/:branch_id/products/:product_key", Menu.ProductController, :show
    get "/branches/:branch_id/advertising/config", AdvertisingController, :config
    post "/branches/:branch_id/advertising/identity", AdvertisingController, :identity
  end

  pipeline :integration_journal do
    plug DelivestWeb.Plugs.IntegrationJournal
  end

  pipeline :zvonok_journal do
    plug DelivestWeb.Plugs.IntegrationJournal,
      provider: :zvonok,
      log_path: "/integrations/zvonok/[REDACTED]",
      log_request: false
  end

  scope "/integrations", DelivestWeb.Integrations do
    pipe_through [:api, :integration_journal]

    post "/crm/:provider/:token", CrmWebhookController, :create
    post "/fiscal/:provider/:token", FiscalCallbackController, :create
  end

  pipeline :yookassa_journal do
    plug DelivestWeb.Plugs.IntegrationJournal, provider: :yookassa
  end

  scope "/integrations", DelivestWeb.Integrations do
    pipe_through [:api, :yookassa_journal]

    post "/yookassa/:token", YookassaWebhookController, :create
  end

  scope "/integrations", DelivestWeb.Integrations do
    pipe_through :zvonok_journal

    get "/zvonok/:token", ZvonokWebhookController, :create, log: false
  end

  pipeline :yandex_eda do
    plug DelivestWeb.Plugs.RateLimit, bucket: :yandex_eda, limit: 600, period: :timer.minutes(1)

    plug DelivestWeb.Plugs.IntegrationJournal,
      provider: :yandex_eda,
      branch_param: "restaurant_id"

    plug DelivestWeb.Plugs.YandexEdaContentType
  end

  pipeline :yandex_eda_auth do
    plug DelivestWeb.Plugs.YandexEdaAuth
  end

  scope "/integrations/yandex-eda", DelivestWeb.Integrations.YandexEda do
    pipe_through :yandex_eda

    post "/security/oauth/token", TokenController, :create

    scope "/" do
      pipe_through :yandex_eda_auth

      get "/restaurants", RestaurantController, :index
      get "/restaurants/availability", RestaurantController, :availability
      get "/places/:restaurant_id/schedule", RestaurantController, :schedule
      get "/places/:restaurant_id/zones", RestaurantController, :zones
      get "/places/:restaurant_id/zone/meta", RestaurantController, :zone_meta
      get "/menu/:restaurant_id/composition", MenuController, :composition
      get "/menu/:restaurant_id/availability", MenuController, :availability

      post "/order", OrderController, :create
      get "/order/:id", OrderController, :show
      put "/order/:id", OrderController, :update
      delete "/order/:id", OrderController, :delete
      get "/order/:id/status", OrderController, :status
      put "/order/:id/status", OrderController, :update_status
      put "/order/:id/courier", OrderController, :courier
      post "/v1/feedback", OrderController, :feedback
    end
  end

  scope "/staff", DelivestWeb.Staff do
    get "/manifest.webmanifest", StaffPwaController, :manifest
    get "/sw.js", StaffPwaController, :worker
  end

  scope "/staff", DelivestWeb.Staff do
    pipe_through :staff_browser

    post "/push/subscriptions", StaffPushController, :subscribe
    delete "/push/subscriptions", StaffPushController, :unsubscribe

    scope "/" do
      pipe_through :login_rate_limit
      post "/auth/log_in", StaffSessionController, :create
    end

    delete "/auth/log_out", StaffSessionController, :delete
    get "/", StaffHomeController, :show
    get "/branches/select/:branch_id", StaffActiveBranchController, :set
    get "/branches/all", StaffActiveBranchController, :all
    get "/integrations/yandex-ads/connect", YandexAdsOAuthController, :connect
    get "/integrations/yandex-ads/callback", YandexAdsOAuthController, :callback
    get "/b/:branch_slug/products/export", StaffMenuExportController, :show
    get "/b/:branch_slug/products/workbook", StaffProductWorkbookController, :show
    get "/b/:branch_slug/printing/:type/:order_id", PrintingController, :show
    get "/b/:branch_slug/printing/:type/:order_id/print", PrintingController, :print
    get "/b/:branch_slug/finance/printing", PrintingController, :settings_redirect
    get "/b/:branch_slug/site-snapshot", StaffSiteSnapshotController, :show
    get "/franchise/site-snapshot", StaffSiteSnapshotController, :show_franchise
    get "/franchise/instance-backup/:id", StaffSiteSnapshotController, :download_instance

    live_dashboard "/metrics",
      metrics: DelivestWeb.Telemetry,
      live_session_name: :staff_metrics,
      request_logger: false,
      on_mount: [
        {DelivestWeb.Hooks.StaffAuth, :default},
        {DelivestWeb.Hooks.StaffAuth, :require_authenticated_staff},
        {DelivestWeb.Hooks.Permission, "logs.read"}
      ]

    live_session :staff_public,
      on_mount: [{DelivestWeb.Hooks.StaffAuth, :default}] do
      scope "/auth" do
        pipe_through :browser
        live "/login", AuthLive.Login, :new
      end
    end

    live_session :staff_dashboard_all,
      layout: {DelivestWeb.Layouts, :staff_app},
      on_mount: [
        {DelivestWeb.Hooks.StaffAuth, :default},
        {DelivestWeb.Hooks.StaffAuth, :require_authenticated_staff},
        {DelivestWeb.Hooks.StaffBranches, :default},
        {DelivestWeb.Hooks.CommandPalette, :default},
        {DelivestWeb.Hooks.FeatureAccess, :default},
        {DelivestWeb.Hooks.StaffPath, :default},
        {DelivestWeb.Hooks.NewOrders, :default}
      ] do
      live "/dashboard", DashboardLive.Index, :all
    end

    live_session :staff_default,
      layout: {DelivestWeb.Layouts, :staff_app},
      on_mount: [
        {DelivestWeb.Hooks.StaffAuth, :default},
        {DelivestWeb.Hooks.StaffAuth, :require_authenticated_staff},
        {DelivestWeb.Hooks.StaffActiveBranch, :optional},
        {DelivestWeb.Hooks.NewOrders, :default},
        {DelivestWeb.Hooks.StaffBranches, :default},
        {DelivestWeb.Hooks.CommandPalette, :default},
        {DelivestWeb.Hooks.IntegrationAccess, :default},
        {DelivestWeb.Hooks.FeatureAccess, :default},
        {DelivestWeb.Hooks.StaffPath, :default}
      ] do
      live "/settings", SettingsLive.Home, :index
      live "/settings/system", SettingsLive.Home, :system
      live "/settings/features", SettingsLive.Index, :index
      live "/settings/data-transfer", SettingsLive.DataTransfer, :index
      live "/settings/data-system", LogLive.Index, :data_system
      live "/franchise/fiscal", ReceiptLive.FiscalSettings, :index
      live "/franchise/printing", ReceiptLive.Printing, :index
      live "/franchise/printing/:type", ReceiptLive.Printing, :editor

      if Mix.env() in [:dev, :test] do
        live "/foundation-gallery", FoundationGalleryLive, :index
      end

      live "/marketing/bonuses", MarketingLive.Bonuses, :index
      live "/branches/select", BranchLive.BranchSelect, :index

      scope "/branches", BranchLive do
        live "/", Branches, :index
        live "/new", Edit, :new
        live "/:slug/edit", Edit, :edit
        live "/:slug/edit/:section", Edit, :section
      end

      scope "/employee", StaffLive do
        live "/", Staffs, :index
        live "/:id/edit", Staffs, :edit
        live "/new", Staffs, :new
      end

      scope "/franchise", FranchiseLive do
        live "/android", Android, :index
        live "/", Index, :index
        live "/documents/:kind", Index, :document
        live "/:section", Index, :section
      end

      scope "/roles", RoleLive do
        live "/", Roles, :index
        live "/:id/edit", Roles, :edit
        live "/new", Roles, :new
      end

      scope "/clients", ClientLive do
        live "/", Clients, :index
        live "/new", Clients, :new
        live "/:id", Show, :show
        live "/:id/edit", Clients, :edit
      end

      scope "/segments", SegmentLive do
        live "/", Index, :index
        live "/new", Index, :new
        live "/:id/edit", Index, :edit
        live "/:id", Index, :show
      end

      scope "/marketing", MarketingLive do
        live "/", Hub, :index
        live "/policies", Index, :index
        live "/new", Index, :new
        live "/:id", Index, :show
        live "/:id/edit", Index, :edit
      end

      live "/statistics", StatisticsLive.Index, :index
      live "/analytics/advertising", AnalyticsLive.Advertising, :index
      live "/analytics/:section", StatisticsLive.Index, :index
      live "/network", StatisticsLive.Index, :network_summary
      live "/network/comparison", StatisticsLive.Index, :network_comparison
      live "/network/sales", StatisticsLive.Index, :network_sales
      live "/network/products", StatisticsLive.Index, :network_products
      live "/network/categories", StatisticsLive.Index, :network_categories
      live "/network/orders", StatisticsLive.Index, :network_orders
      live "/network/cancellations", StatisticsLive.Index, :network_cancellations
      live "/network/channels", StatisticsLive.Index, :network_channels
      live "/network/sources", StatisticsLive.Index, :network_sources
      live "/network/funnel", StatisticsLive.Index, :network_funnel
      live "/network/customers", StatisticsLive.Index, :network_customers
      live "/network/advertising", AnalyticsLive.Advertising, :network_advertising
      live "/network/money", NetworkOperationsLive, :money
      live "/network/payments", NetworkOperationsLive, :payments
      live "/network/refunds", NetworkOperationsLive, :refunds
      live "/network/receipts", NetworkOperationsLive, :receipts
      live "/network/delivery", NetworkOperationsLive, :delivery
      live "/network/promotions", NetworkOperationsLive, :promotions
      live "/network/loyalty", NetworkOperationsLive, :loyalty
      live "/diagnostics", DiagnosticsLive.Index, :index

      scope "/integrations", IntegrationLive do
        live "/", Index, :index
        live "/zvonok", Zvonok, :index
        live "/dadata", Dadata, :index
        live "/yookassa", Yookassa, :index
        live "/yandex-eda", YandexEdaShared, :index
        live "/yandex-ads", YandexAds, :index
      end

      scope "/logs", LogLive do
        live "/", Index, :events
        live "/raw", Index, :raw
        live "/errors", Index, :errors
      end
    end

    scope "/b/:branch_slug" do
      live_session :kitchen,
        layout: {DelivestWeb.Layouts, :staff_app},
        on_mount: [
          {DelivestWeb.Hooks.StaffAuth, :default},
          {DelivestWeb.Hooks.StaffAuth, :require_authenticated_staff},
          {DelivestWeb.Hooks.StaffActiveBranch, :default},
          {DelivestWeb.Hooks.StaffBranches, :default},
          {DelivestWeb.Hooks.CommandPalette, :default},
          {DelivestWeb.Hooks.StaffPath, :default},
          {DelivestWeb.Hooks.FeatureAccess, :default},
          {DelivestWeb.Hooks.Permission, "orders.cook"}
        ] do
        live "/kitchen", KitchenLive.Index, :index
      end

      live_session :pos,
        layout: {DelivestWeb.Layouts, :staff_app},
        on_mount: [
          {DelivestWeb.Hooks.StaffAuth, :default},
          {DelivestWeb.Hooks.StaffAuth, :require_authenticated_staff},
          {DelivestWeb.Hooks.StaffActiveBranch, :default},
          {DelivestWeb.Hooks.StaffBranches, :default},
          {DelivestWeb.Hooks.CommandPalette, :default},
          {DelivestWeb.Hooks.FeatureAccess, :default},
          {DelivestWeb.Hooks.StaffPath, :default},
          {DelivestWeb.Hooks.Permission, "pos.use"}
        ] do
        live "/pos", PosLive.Index, :index
      end

      live_session :staff_need_branch,
        layout: {DelivestWeb.Layouts, :staff_app},
        on_mount: [
          {DelivestWeb.Hooks.StaffAuth, :default},
          {DelivestWeb.Hooks.StaffAuth, :require_authenticated_staff},
          {DelivestWeb.Hooks.StaffActiveBranch, :default},
          {DelivestWeb.Hooks.NewOrders, :default},
          {DelivestWeb.Hooks.StaffBranches, :default},
          {DelivestWeb.Hooks.CommandPalette, :default},
          {DelivestWeb.Hooks.IntegrationAccess, :default},
          {DelivestWeb.Hooks.FeatureAccess, :default},
          {DelivestWeb.Hooks.StaffPath, :default}
        ] do
        live "/dashboard", DashboardLive.Index, :index
        live "/statistics", StatisticsLive.Index, :index
        live "/analytics/:section", StatisticsLive.Index, :index
        live "/advertising-links", AdvertisingLive.Index, :index
        live "/delivery", DeliveryLive.Index, :index
        live "/delivery/address", DeliveryLive.Address, :index
        live "/delivery/zones", DeliveryLive.Zones, :index
        live "/delivery/couriers", DeliveryLive.Couriers, :index
        live "/deliveries", CourierLive.Index, :index
        live "/couriers", CourierLive.Board, :index
        live "/finance/payments", FinanceLive.Payments, :index
        live "/finance/transactions", FinanceLive.Transactions, :index
        live "/finance/receipts", ReceiptLive.Index, :index

        scope "/integrations", IntegrationLive do
          live "/", Index, :index
          live "/recovery", Recovery, :index
          live "/frontpad", Frontpad, :index
          live "/ycart", Ycart, :index
          live "/vk-ads", VkAds, :index
          live "/iiko", Iiko, :index
          live "/rkeeper", Rkeeper, :index
          live "/routes", Routes, :index
          live "/zvonok", Zvonok, :index
          live "/dadata", Dadata, :index
          live "/yookassa", Yookassa, :index
          live "/yandex-eda", YandexEda, :index
          live "/yandex-delivery", YandexDelivery, :index
          live "/fiscal", Fiscal, :index
        end

        scope "/categories", CategoryLive do
          live "/", Categories, :index
          live "/:id/edit", Categories, :edit
          live "/:id/products", Categories, :products
          live "/new", Categories, :new
        end

        scope "/products", ProductLive do
          live "/", Products, :index
          live "/bulk", Bulk, :index
          live "/operations", Operations, :index
          live "/stops", StopList, :index
          live "/modifiers", Modifiers, :index
          live "/collections", Collections, :index
          live "/suggested", Suggested, :index
          live "/tags", Tags, :index
          live "/tags/new", Tags, :new
          live "/tags/:id/edit", Tags, :edit
          live "/:id/edit", Products, :edit
          live "/new", Products, :new
          live "/:id", Products, :show
        end

        scope "/menu", MenuLive do
          live "/popular", Popular, :index
        end

        scope "/stocks", StockLive do
          live "/", Stocks, :index
          live "/:id/edit", Stocks, :edit
          live "/new", Stocks, :new
        end

        live "/loyalty", LoyaltyLive.Index, :index

        scope "/promotions", PromotionLive do
          live "/", Promotions, :index
          live "/new", Promotions, :new
          live "/new/full", Promotions, :full
          live "/new/first-order", Promotions, :first_order
          live "/sale", Promotions, :sale
          live "/:id/edit", Promotions, :edit
          live "/:id/codes", Promotions, :codes
        end

        scope "/orders", OrderLive do
          live "/", Orders, :index
          live "/new", OrderForm, :new
          live "/:id/edit", OrderForm, :edit
          live "/:id", Orders, :show
        end
      end
    end
  end

  scope "/seo", DelivestWeb.Seo do
    get "/head", SeoController, :head
    get "/content", SeoController, :content
    get "/landing-status", SeoController, :landing_status
    get "/branches/:branch_slug/catalog.xml", CatalogController, :show
    get "/robots.txt", SeoController, :robots
    get "/sitemap.xml", SeoController, :sitemap
    get "/sitemaps/pages.xml", SitemapController, :pages
    get "/sitemaps/:branch_slug/categories.xml", SitemapController, :categories
    get "/sitemaps/:branch_slug/products/:page_file", SitemapController, :products
    get "/site.webmanifest", SeoController, :manifest
    get "/favicon.ico", SeoController, :favicon
  end

  scope "/" do
    pipe_through :staff_browser

    get "/", DelivestWeb.PageController, :home
  end

  scope "/board", DelivestWeb do
    pipe_through :browser

    live_session :board, layout: {DelivestWeb.Layouts, :kitchen} do
      live "/:token", BoardLive.Index, :index
    end
  end

  scope "/" do
    pipe_through :browser

    get "/locale/:locale", DelivestWeb.Staff.StaffLocaleController, :set
    forward "/swaggerui", OpenApiSpex.Plug.SwaggerUI, path: "/api/openapi"
  end

  scope "/api" do
    pipe_through :api

    get "/openapi", OpenApiSpex.Plug.RenderSpec, spec: DelivestWeb.OpenApi
    get "/scalar/openapi", DelivestWeb.Plugs.ScalarSpec, []
  end

  scope "/api" do
    get "/reference", DelivestWeb.Plugs.ScalarReference, []
  end

  if Application.compile_env(:delivest, :dev_routes) do
    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: DelivestWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end

    scope "/dev/atol/api", DelivestWeb.Dev do
      post "/auth/v1/gettoken", AtolStubController, :token
      get "/kkt/v1/cash-registers", AtolStubController, :cash_registers
    end

    scope "/dev/atol/possystem/v5", DelivestWeb.Dev do
      pipe_through :api

      post "/getToken", AtolStubController, :token
      get "/:group/report/:uuid", AtolStubController, :report
      post "/:group/:operation", AtolStubController, :register
    end
  end
end
