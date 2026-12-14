defmodule DelivestWeb.Staff.FranchiseLive.Sections do
  use Gettext, backend: DelivestWeb.Gettext

  @ids ~w(brand maintenance auth cutlery seller communications timezone rating logo images documents analytics fiscal snapshot)a

  def all, do: Enum.map(@ids, &describe/1)

  def groups(staff, settings) do
    appearance = [
      %{describe(:brand) | description: settings.name},
      describe(:logo),
      describe(:images)
    ]

    appearance =
      if Delivest.Identity.can?(staff, "admin"),
        do: appearance ++ [describe(:rating)],
        else: appearance

    android =
      section(
        :android,
        "hero-device-phone-mobile",
        gettext("Android application"),
        gettext("Application profiles, domains and RuStore publishing.")
      )

    printing =
      section(
        :printing,
        "hero-printer",
        gettext("Print templates"),
        gettext("Receipt, kitchen and order layouts across all branches.")
      )

    bonuses =
      section(
        :bonuses,
        "hero-star",
        gettext("Bonuses"),
        gettext("Common bonus rules and branch settings.")
      )

    analytics = describe(:analytics)

    integrations =
      section(
        :integrations,
        "hero-puzzle-piece",
        gettext("Shared connections"),
        gettext("Providers configured across all branches.")
      )

    [
      {:appearance, gettext("Appearance"), appearance ++ [android]},
      {:checkout, gettext("Checkout"), Enum.map([:auth, :cutlery], &describe/1)},
      {:seller, gettext("Seller and legal documents"),
       Enum.map([:seller, :documents], &describe/1)},
      {:printing, gettext("Printing"), [printing]},
      {:fiscal, gettext("Finance"), [describe(:fiscal)]},
      {:operations, gettext("Network operation"),
       [%{describe(:timezone) | description: settings.timezone}, describe(:maintenance)]},
      {:marketing, gettext("Marketing and analytics"),
       [
         %{bonuses | path: "/staff/marketing/bonuses"},
         describe(:communications),
         %{analytics | path: "/staff/settings/features#settings-group-analytics"}
       ]},
      {:connections, gettext("Integrations"),
       if(Delivest.Identity.can?(staff, "integrations.read"),
         do: [%{integrations | path: "/staff/integrations"}],
         else: []
       )}
    ]
    |> Enum.reject(fn {_id, _label, rows} -> rows == [] end)
  end

  def export_sections do
    [
      %{
        id: "storefront",
        title: gettext("Storefront"),
        description:
          gettext("Address, contacts, working hours, delivery settings and delivery zones.")
      },
      %{
        id: "catalog",
        title: gettext("Catalog"),
        description: gettext("Categories, products, modifiers and photos for every branch.")
      },
      %{
        id: "franchise",
        title: gettext("Franchise settings"),
        description: gettext("Brand, seller details and legal documents.")
      },
      %{
        id: "integrations",
        title: gettext("Integrations"),
        description:
          gettext("CRM, fiscal, channels, delivery and payment settings, including secret keys.")
      }
    ]
  end

  def fetch(slug) do
    case Enum.find(@ids, &(Atom.to_string(&1) == slug)) do
      nil -> :error
      id -> {:ok, describe(id)}
    end
  end

  def describe(:brand),
    do:
      section(
        :brand,
        "hero-swatch",
        gettext("Brand"),
        gettext("Name, site description and brand color.")
      )

  def describe(:auth),
    do:
      section(
        :auth,
        "hero-user-circle",
        gettext("Customer sign-in"),
        gettext("Whether customers must sign in before placing an order.")
      )

  def describe(:maintenance),
    do:
      section(
        :maintenance,
        "hero-wrench-screwdriver",
        gettext("Maintenance"),
        gettext(
          "Temporarily close every public storefront while keeping staff and existing orders available."
        )
      )

  def describe(:cutlery),
    do:
      section(
        :cutlery,
        "hero-sparkles",
        gettext("Cutlery with orders"),
        gettext("Free cutlery for orders placed on the site.")
      )

  def describe(:seller),
    do:
      section(
        :seller,
        "hero-identification",
        gettext("Seller details"),
        gettext("Shown in the site footer and inserted into the legal documents.")
      )

  def describe(:timezone),
    do:
      section(
        :timezone,
        "hero-clock",
        gettext("Time zone"),
        gettext("Default time zone for the network.")
      )

  def describe(:rating),
    do:
      section(
        :rating,
        "hero-star",
        gettext("Yandex rating"),
        gettext("Network rating and review count.")
      )

  def describe(:communications),
    do:
      section(
        :communications,
        "hero-chat-bubble-left-right",
        gettext("Marketing Push messages"),
        gettext("Message frequency limits across all branches.")
      )

  def describe(:logo),
    do:
      section(
        :logo,
        "hero-photo",
        gettext("Logo"),
        gettext("Shown in the site header and menu instead of the name.")
      )

  def describe(:images),
    do:
      section(
        :images,
        "hero-device-phone-mobile",
        gettext("Icon and link preview"),
        gettext("Shown in the browser tab, on the phone home screen and when the link is shared.")
      )

  def describe(:analytics),
    do:
      section(
        :analytics,
        "hero-chart-bar",
        gettext("Network analytics"),
        gettext("Extended analytics and branch comparison across the network.")
      )

  def describe(:documents),
    do:
      section(
        :documents,
        "hero-document-text",
        gettext("Legal documents"),
        gettext(
          "Default templates already contain your details. Have a lawyer check them before publishing."
        )
      )

  def describe(:fiscal),
    do:
      section(
        :fiscal,
        "hero-banknotes",
        gettext("Network fiscal settings"),
        gettext("Fiscal receipts and branch providers.")
      )

  def describe(:snapshot),
    do:
      section(
        :snapshot,
        "hero-archive-box-arrow-down",
        gettext("Full instance backup"),
        gettext("Export or restore the entire database and every stored file.")
      )

  defp section(id, icon, title, description),
    do: %{
      id: id,
      icon: icon,
      title: title,
      description: description,
      path: "/staff/franchise/#{id}"
    }
end
