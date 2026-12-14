defmodule DelivestWeb.Staff.BranchLive.Sections do
  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.{Delivery, Features, Gateway, Identity, Payments}

  @ids ~w(general status rating cancellation fulfillment timing location hours preorders kitchen board links analytics snapshot)a
  @child_permissions ~w(delivery.read finance.read integrations.read orders.update promotions.read)

  def list_access?(staff),
    do: Identity.can_any?(staff, ["branches.read" | @child_permissions])

  def profile_access?(staff),
    do: Identity.can?(staff, "branches.read") and Identity.can?(staff, "branches.update")

  # Callers have already resolved the branch from the employee's accessible branches.
  def overview_access?(staff),
    do: profile_access?(staff) or Identity.can_any?(staff, @child_permissions)

  def topics(staff, branch) do
    profile? = profile_access?(staff)
    delivery? = Identity.can?(staff, "delivery.read")
    admin? = Identity.can?(staff, "admin")

    marketing? = Identity.can?(staff, "promotions.read")
    gateway = if profile? or marketing?, do: Gateway.mode(branch)
    promotions? = marketing? and Features.enabled?("promotions", {:branch, branch.id})

    bonuses? =
      marketing? and gateway.areas.loyalty == :own and
        Features.enabled?("loyalty", {:branch, branch.id})

    [
      {gettext("Branch profile"), if(profile?, do: [:general, :location], else: [])},
      {gettext("Storefront"), if(profile?, do: [:status, :links, :rating], else: [])},
      {gettext("Order rules"),
       if(profile?, do: [:hours, :preorders, :fulfillment, :cancellation], else: [])},
      {gettext("Delivery"), [delivery? && :delivery, (delivery? or profile?) && :timing]},
      {gettext("Payment"), [Identity.can?(staff, "finance.read") && :payments]},
      {gettext("Kitchen and pickup"), if(profile?, do: [{:kitchen, gateway}, :board], else: [])},
      {gettext("Channels and integrations"),
       [Identity.can?(staff, "integrations.read") && :integrations]},
      {gettext("Marketing and analytics"),
       [
         promotions? && :promotions,
         bonuses? && :bonuses,
         admin? && :loyalty_access,
         admin? && :analytics
       ]},
      {gettext("Branch data"), if(profile?, do: [:snapshot], else: [])}
    ]
    |> Enum.map(fn {title, keys} -> {title, for(key <- keys, key, do: entry(key, branch))} end)
    |> Enum.reject(fn {_, entries} -> entries == [] end)
  end

  defp entry(:delivery, branch),
    do: %{
      id: "branch-delivery-card",
      path: "/staff/b/#{branch.slug}/delivery",
      icon: "hero-truck",
      title: gettext("Delivery zones, addresses and couriers"),
      description:
        if(Delivery.get_settings(branch.id).map_address == false,
          do: gettext("Customers enter their address manually"),
          else: gettext("Customers select their address on the map")
        )
    }

  defp entry(:payments, branch),
    do: %{
      id: "branch-payment-card",
      path: "/staff/b/#{branch.slug}/finance/payments",
      icon: "hero-credit-card",
      title: gettext("Payment methods"),
      description: payment_summary(branch)
    }

  defp entry(:integrations, branch),
    do: %{
      id: "branch-integrations-card",
      path: "/staff/b/#{branch.slug}/integrations",
      icon: "hero-puzzle-piece",
      title: gettext("Branch connections"),
      description: nil
    }

  defp entry(:promotions, branch),
    do: %{
      id: "branch-promotions-card",
      path: "/staff/b/#{branch.slug}/promotions",
      icon: "hero-tag",
      title: gettext("Discounts & promo codes"),
      description: nil
    }

  defp entry(:bonuses, branch),
    do: %{
      id: "branch-bonuses-card",
      path: "/staff/b/#{branch.slug}/loyalty",
      icon: "hero-star",
      title: gettext("Branch bonus program"),
      description: nil
    }

  defp entry(:loyalty_access, branch),
    do: %{
      id: "branch-loyalty-access",
      path: "/staff/settings/features?branch=#{branch.slug}&feature=loyalty",
      icon: "hero-adjustments-horizontal",
      title: gettext("Bonus program availability"),
      description: nil
    }

  defp entry(:analytics, branch),
    do: %{
      id: "branch-analytics-card",
      path: "/staff/settings/features?branch=#{branch.slug}#settings-group-analytics",
      icon: "hero-chart-bar",
      title: gettext("Available reports"),
      description: nil
    }

  defp entry({:kitchen, gateway}, branch) do
    Map.put(entry(:kitchen, branch), :description, kitchen_summary(branch, gateway))
  end

  defp entry(key, branch) do
    section = describe(key)

    section
    |> Map.merge(%{
      description: section_summary(key, branch, section.description),
      id: "branch-section-#{key}",
      path: "/staff/branches/#{branch.slug}/edit/#{key}"
    })
  end

  defp section_summary(:status, branch, _) do
    cond do
      not branch.is_active -> gettext("Branch is not active")
      branch.info && branch.info.maintenance_enabled -> gettext("Maintenance for this branch")
      true -> gettext("Active")
    end
  end

  defp section_summary(:location, %{info: %{address: address}}, _) when is_binary(address),
    do: address

  defp section_summary(_key, _branch, description), do: description

  defp kitchen_summary(branch, gateway) do
    cond do
      gateway.areas.kitchen == :crm ->
        gateway.name

      not Features.enabled?("kitchen", {:branch, branch.id}) ->
        gettext("This capability is disabled")

      branch.info && branch.info.kitchen && branch.info.kitchen.enabled ->
        gettext("Enabled")

      true ->
        gettext("Disabled")
    end
  end

  defp payment_summary(branch) do
    settings = Payments.settings(branch)

    [
      settings.cash && gettext("Cash to the courier"),
      settings.card_offline && gettext("Card to the courier"),
      settings.online && gettext("Online payment (YooKassa)")
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  def all, do: Enum.map(@ids, &describe/1)

  def fetch(slug) do
    case Enum.find(@ids, &(Atom.to_string(&1) == slug)) do
      nil -> :error
      id -> {:ok, describe(id)}
    end
  end

  def describe(:general),
    do: section(:general, "hero-building-storefront", gettext("Branch details"), nil)

  def describe(:status),
    do: section(:status, "hero-building-storefront", gettext("Publication and maintenance"), nil)

  def describe(:rating),
    do: section(:rating, "hero-star", gettext("Manual rating"), nil)

  def describe(:preorders),
    do: section(:preorders, "hero-calendar-days", gettext("Preorders"), nil)

  def describe(:cancellation),
    do: section(:cancellation, "hero-arrow-uturn-left", gettext("Customer cancellation"), nil)

  def describe(:fulfillment),
    do:
      section(
        :fulfillment,
        "hero-shopping-bag",
        gettext("Fulfillment methods"),
        gettext(
          "Choose how customers can receive orders. Each method can be turned off independently."
        )
      )

  def describe(:location),
    do:
      section(
        :location,
        "hero-map-pin",
        gettext("Branch address and map pin"),
        gettext("The address and the point of the branch for customers and the pickup map.")
      )

  def describe(:timing),
    do:
      section(
        :timing,
        "hero-clock",
        gettext("Order timing"),
        gettext("Choose the customer delivery time and optional kitchen estimates.")
      )

  def describe(:hours), do: section(:hours, "hero-clock", gettext("Working Hours"), nil)

  def describe(:kitchen),
    do:
      section(
        :kitchen,
        "hero-fire",
        gettext("Kitchen"),
        gettext(
          "The kitchen screen shows orders being cooked. Without it, or with Frontpad, the operator marks orders ready."
        )
      )

  def describe(:board),
    do:
      section(
        :board,
        "hero-tv",
        gettext("Pickup board"),
        gettext("A screen in the hall with the numbers of orders being cooked and ready.")
      )

  def describe(:links),
    do: section(:links, "hero-chat-bubble-left-right", gettext("Social Links & Messengers"), nil)

  def describe(:analytics),
    do:
      section(
        :analytics,
        "hero-chart-bar",
        gettext("Analytics and tracking"),
        gettext("Customer segments, sales funnel and extended analytics.")
      )

  def describe(:snapshot),
    do:
      section(
        :snapshot,
        "hero-archive-box-arrow-down",
        gettext("Site snapshot"),
        gettext("Export and import branch settings, catalog and images.")
      )

  defp section(id, icon, title, description),
    do: %{id: id, icon: icon, title: title, description: description}
end
