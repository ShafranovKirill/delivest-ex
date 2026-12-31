defmodule DelivestWeb.StaffProfileMenu do
  use DelivestWeb, :html

  import Delivest.Identity.Acl

  attr :current_staff, :map, required: true

  def staff_profile_menu(assigns) do
    staff_name =
      if assigns.current_staff.name in [nil, ""],
        do: gettext("Staff"),
        else: assigns.current_staff.name

    assigns =
      assigns
      |> assign(:staff_name, staff_name)
      |> assign(:initial, staff_name |> String.first() |> String.upcase())
      |> assign(:current_locale, Gettext.get_locale(DelivestWeb.Gettext))

    ~H"""
    <div id="staff-profile" class="staff-profile relative min-w-0 flex-1">
      <button
        id="staff-profile-trigger"
        type="button"
        popovertarget="staff-profile-menu"
        data-profile-trigger
        aria-haspopup="menu"
        aria-controls="staff-profile-menu"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        aria-label={gettext("Profile: %{name}", name: @staff_name)}
        title={@staff_name}
        data-slot="sidebar-menu-button"
        class="staff-profile-trigger"
      >
        <span class="staff-menu-avatar staff-avatar">
          {@initial}
        </span>
        <span class="staff-sidebar-label min-w-0 flex-1">
          <span class="block truncate text-sm font-semibold leading-tight">{@staff_name}</span>
          <span class="block truncate text-xs text-base-content/60">{@current_staff.role.name}</span>
        </span>
        <.icon
          name="hero-chevron-up-down"
          class="staff-sidebar-label staff-profile-chevron size-4 shrink-0 text-base-content/55"
        />
      </button>

      <ul
        id="staff-profile-menu"
        data-profile-menu
        data-action-menu
        data-module="/assets/js/staff_menus.js"
        popover="auto"
        phx-hook="StaffProfileDropdown"
        role="menu"
        aria-labelledby="staff-profile-trigger"
        data-slot="dropdown-menu-content"
        class="staff-profile-menu"
      >
        <li role="presentation" data-slot="dropdown-menu-label" class="staff-menu-identity">
          <span class="staff-menu-avatar staff-avatar">{@initial}</span>
          <span class="min-w-0"><span class="block truncate font-medium">{@staff_name}</span><span class="block truncate text-xs staff-muted">{@current_staff.role.name}</span></span>
        </li>
        <li role="separator" class="staff-menu-separator"></li>
        <li role="none" class="staff-menu-preference">
          <div
            class="staff-menu-segments staff-menu-languages"
            role="group"
            aria-label={gettext("Language")}
          >
            <span :if={@current_locale == "ru"} lang="ru" aria-current="true">Русский</span>
            <.link :if={@current_locale != "ru"} href={~p"/locale/ru"} lang="ru">Русский</.link>
            <span :if={@current_locale == "en"} lang="en" aria-current="true">English</span>
            <.link :if={@current_locale != "en"} href={~p"/locale/en"} lang="en">English</.link>
          </div>
        </li>
        <li role="none" class="staff-menu-preference">
          <div
            class="staff-menu-segments staff-menu-themes"
            role="group"
            aria-label={gettext("Theme")}
          >
            <button
              :for={
                {mode, icon, label} <- [
                  {"system", "hero-computer-desktop", gettext("System")},
                  {"dark", "hero-moon", gettext("Dark Mode")},
                  {"light", "hero-sun", gettext("Light Mode")}
                ]
              }
              id={"header-theme-#{mode}"}
              type="button"
              aria-label={label}
              title={label}
              aria-checked="false"
              phx-click={JS.dispatch("phx:set-theme")}
              data-phx-theme={mode}
            >
              <.icon name={icon} class="size-4" />
            </button>
          </div>
        </li>
        <li :if={can?(@current_staff, "orders.read")} role="presentation" class="staff-menu-section">
          {gettext("New orders")}
        </li>
        <li :if={can?(@current_staff, "orders.read")} role="none" class="staff-menu-control">
          <DelivestWeb.OrderSoundToggle.order_sound_toggle />
        </li>
        <li role="none" class="staff-menu-control">
          <DelivestWeb.StaffPushToggle.staff_push_toggle id="header-push-toggle" />
        </li>
        <li role="separator" class="staff-menu-separator"></li>
        <li role="none" class="staff-menu-control">
          <.link
            href={~p"/staff/auth/log_out"}
            method="delete"
            class="staff-menu-destructive"
          >
            <.icon name="hero-arrow-right-on-rectangle" class="size-4" /> {gettext("Log out")}
          </.link>
        </li>
        <li
          id="app-version"
          role="presentation"
          class="staff-menu-version"
        >
          v{Application.get_env(:delivest, :version, "dev")}
        </li>
      </ul>
    </div>
    """
  end
end
