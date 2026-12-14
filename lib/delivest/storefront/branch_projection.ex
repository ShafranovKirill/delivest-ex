defmodule Delivest.Storefront.BranchProjection do
  @moduledoc "Builds the public branch representation with batched reads."

  alias Delivest.{Delivery, Features, Gateway, LocalTime, Loyalty}
  alias Delivest.Franchise.SettingsStore
  alias Delivest.Identity.Branch.{FulfillmentSettings, LoyaltySettings, PaymentSettings}
  alias Delivest.Integrations.{StaffAccess, Yookassa}

  @features [
    "notifications",
    "analytics_funnel",
    "analytics_links",
    "stocks",
    "promotions",
    "couriers",
    "loyalty"
  ]

  def prepare(branches) when is_list(branches) do
    ids = Enum.map(branches, & &1.id)
    with_info = Enum.filter(branches, &match?(%{info: %{id: _}}, &1))
    info_ids = Enum.map(with_info, & &1.id)
    gates = Features.enabled_branches_many(@features, ids)
    integration_access = StaffAccess.snapshot()
    yandex_delivery_enabled = Map.fetch!(integration_access, :yandex_delivery)

    own_loyalty =
      with_info
      |> Enum.filter(&(Gateway.mode(&1, integration_access).areas.loyalty == :own))
      |> MapSet.new(& &1.id)

    franchise = SettingsStore.get_uncached()

    delivery = if info_ids == [], do: %{}, else: Delivery.get_settings_many(info_ids)

    payment_ready =
      if Enum.any?(with_info, &match?(%PaymentSettings{}, &1.info.payments)),
        do: Yookassa.ready_snapshot?(),
        else: false

    loyalty_policy =
      if Enum.any?(with_info, &match?(%LoyaltySettings{}, &1.info.loyalty)),
        do: Loyalty.policy(franchise),
        else: nil

    fallback_timezone =
      if Enum.any?(with_info, &is_nil(&1.info.timezone)),
        do: LocalTime.timezone(franchise),
        else: nil

    timezones =
      Map.new(with_info, fn branch ->
        {branch.id, branch.info.timezone || fallback_timezone}
      end)

    %{
      branches: branches,
      notification_capabilities: Map.fetch!(gates, "notifications"),
      analytics_capabilities: Map.fetch!(gates, "analytics_funnel"),
      links_capabilities: Map.fetch!(gates, "analytics_links"),
      optional_capabilities: Map.take(gates, ~w(stocks promotions couriers loyalty)),
      own_loyalty: own_loyalty,
      yandex_delivery_enabled: yandex_delivery_enabled,
      delivery_settings: delivery,
      payment_ready: payment_ready,
      loyalty_policy: loyalty_policy,
      franchise_maintenance: franchise.maintenance_enabled,
      timezones: timezones
    }
  end

  def index(%{
        branches: branches,
        notification_capabilities: capabilities,
        analytics_capabilities: analytics,
        links_capabilities: links,
        optional_capabilities: optional,
        own_loyalty: own_loyalty,
        yandex_delivery_enabled: yandex_delivery_enabled,
        delivery_settings: delivery,
        payment_ready: payment_ready,
        loyalty_policy: loyalty_policy,
        franchise_maintenance: franchise_maintenance,
        timezones: timezones
      }) do
    prepared =
      {delivery, payment_ready, loyalty_policy, timezones, franchise_maintenance, optional,
       own_loyalty, yandex_delivery_enabled}

    Enum.map(branches, &branch_data(&1, capabilities, analytics, links, prepared))
  end

  def show(%{
        branch: branch,
        notification_capabilities: capabilities,
        analytics_capabilities: analytics,
        links_capabilities: links,
        optional_capabilities: optional,
        own_loyalty: own_loyalty,
        yandex_delivery_enabled: yandex_delivery_enabled,
        delivery_settings: delivery,
        payment_ready: payment_ready,
        loyalty_policy: loyalty_policy,
        franchise_maintenance: franchise_maintenance,
        timezones: timezones
      }) do
    branch_data(
      branch,
      capabilities,
      analytics,
      links,
      {delivery, payment_ready, loyalty_policy, timezones, franchise_maintenance, optional,
       own_loyalty, yandex_delivery_enabled}
    )
  end

  def compact(branch) do
    info_fields =
      ~w(address city phone_number manual_rating latitude longitude timezone
                     working_hours special_hours intake maintenance fulfillment_methods preorder_enabled preorder_when_closed preorder_days)a

    branch
    |> Map.take([:id, :slug, :name, :branch_info])
    |> Map.put(:is_active, true)
    |> Map.update!(:branch_info, fn info -> if info, do: Map.take(info, info_fields) end)
  end

  defp branch_data(branch, capabilities, analytics, links, prepared) do
    %{
      id: branch.id,
      name: branch.name,
      slug: branch.slug,
      is_active: branch.is_active,
      branch_info: branch_info(branch.info, branch, capabilities, analytics, links, prepared)
    }
  end

  defp effective_time(%{timing: %Delivest.Oms.OrderTiming.Settings{mode: :calculated}} = info) do
    settings = timing(info)

    settings.kitchen_minutes + settings.packing_minutes + settings.travel_minutes +
      intake(info).extra_minutes
  end

  defp effective_time(%{delivery_time: time}) when is_integer(time) and time > 0, do: time
  defp effective_time(_info), do: 60

  defp fixed_time(%{delivery_time: time}) when is_integer(time) and time > 0, do: time
  defp fixed_time(_info), do: 60

  defp intake(%{intake: %Delivest.Identity.Branch.IntakeSettings{} = intake}) do
    status = Delivest.Intake.status_of(intake, DateTime.utc_now())

    %{
      mode: status.mode,
      extra_minutes: status.extra_minutes,
      until: status.until,
      reason: status.reason
    }
  end

  defp intake(_info), do: %{mode: :normal, extra_minutes: 0, until: nil, reason: nil}

  defp payment_methods(
         %{payments: %Delivest.Identity.Branch.PaymentSettings{} = payments},
         ready?
       ),
       do:
         Delivest.Identity.Branch.PaymentSettings.enabled(
           payments,
           ready?
         )

  defp payment_methods(_info, _ready?), do: [:cash, :card_offline]

  defp delivery_settings(branch_id, prepared) do
    settings = Map.fetch!(prepared, branch_id)

    %{
      map_address: settings.map_address != false,
      address_mode_set: settings.address_mode_set == true,
      show_city: settings.map_address == false and settings.show_city == true,
      operator_address: settings.map_address == false and settings.operator_address == true
    }
  end

  defp loyalty(
         %{loyalty: %Delivest.Identity.Branch.LoyaltySettings{} = loyalty},
         _branch,
         policy,
         gate_enabled?,
         own_loyalty?
       ) do
    loyalty = %{
      loyalty
      | per_rubles: policy.per_rubles,
        stars: policy.stars,
        expire_days: policy.expire_days
    }

    enabled = gate_enabled? and loyalty.enabled and own_loyalty?

    %{
      enabled: enabled,
      per_rubles: loyalty.per_rubles,
      stars: loyalty.stars,
      expire_days: loyalty.expire_days,
      spend_enabled: enabled and loyalty.spend_enabled == true,
      max_percent: loyalty.max_percent || 50
    }
  end

  defp loyalty(_info, _branch, _policy, _gate_enabled?, _own_loyalty?),
    do: %{
      enabled: false,
      per_rubles: nil,
      stars: nil,
      expire_days: nil,
      spend_enabled: false,
      max_percent: nil
    }

  defp branch_info(
         %Ecto.Association.NotLoaded{},
         _branch,
         _capabilities,
         _analytics,
         _links,
         _prepared
       ),
       do: nil

  defp branch_info(nil, _branch, _capabilities, _analytics, _links, _prepared), do: nil

  defp branch_info(
         info,
         branch,
         capabilities,
         analytics,
         links,
         {delivery, payment_ready, loyalty_policy, timezones, franchise_maintenance, optional,
          own_loyalty, yandex_delivery_enabled}
       ) do
    fulfillment = info.fulfillment || %FulfillmentSettings{}

    %{
      id: info.id,
      address: info.address,
      city: info.city,
      timezone: Map.fetch!(timezones, branch.id),
      latitude: info.latitude,
      longitude: info.longitude,
      phone_number: info.phone_number,
      delivery_time: effective_time(info),
      timing_mode: timing(info).mode,
      fixed_delivery_minutes: fixed_time(info),
      kitchen_minutes: timing(info).kitchen_minutes,
      packing_minutes: timing(info).packing_minutes,
      travel_minutes: timing(info).travel_minutes,
      manual_rating: info.manual_rating,
      intake: intake(info),
      maintenance:
        Delivest.Storefront.Maintenance.status_of(franchise_maintenance, info.maintenance_enabled),
      fulfillment_methods: FulfillmentSettings.enabled(fulfillment),
      preorder_enabled: fulfillment.preorder_enabled,
      preorder_when_closed: fulfillment.preorder_when_closed,
      preorder_days: fulfillment.preorder_days,
      delivery: delivery_settings(branch.id, delivery),
      payment_methods: payment_methods(info, payment_ready),
      loyalty:
        loyalty(
          info,
          branch,
          loyalty_policy,
          MapSet.member?(optional["loyalty"], branch.id),
          MapSet.member?(own_loyalty, branch.id)
        ),
      notifications_enabled: MapSet.member?(capabilities, branch.id),
      analytics_funnel_enabled: MapSet.member?(analytics, branch.id),
      analytics_links_enabled: MapSet.member?(links, branch.id),
      stocks_enabled: MapSet.member?(optional["stocks"], branch.id),
      promotions_enabled: MapSet.member?(optional["promotions"], branch.id),
      couriers_enabled: MapSet.member?(optional["couriers"], branch.id),
      yandex_delivery_enabled: yandex_delivery_enabled,
      working_hours: info.working_hours || %{},
      special_hours: info.special_hours || %{},
      vk_url: info.vk_url,
      whatsapp_url: info.whatsapp_url,
      instagram_url: info.instagram_url,
      ycart_settings: info.ycart_settings || %{},
      vk_ads: Delivest.Identity.Branch.VkAdsSettings.public_config(info.vk_ads)
    }
  end

  defp timing(%{timing: %Delivest.Oms.OrderTiming.Settings{} = settings}), do: settings
  defp timing(_info), do: %Delivest.Oms.OrderTiming.Settings{}
end
