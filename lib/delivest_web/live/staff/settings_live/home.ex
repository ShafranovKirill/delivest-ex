defmodule DelivestWeb.Staff.SettingsLive.Home do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.SettingsComponents, only: [settings_cards: 1, settings_card: 1]
  alias DelivestWeb.StaffNav
  alias DelivestWeb.Hooks.StaffActiveBranch

  @impl true
  def handle_params(params, _uri, socket) do
    branch = StaffActiveBranch.for_params(socket.assigns, params)
    staff = socket.assigns.current_staff
    entries = StaffNav.settings_entries(staff, branch)
    system? = socket.assigns.live_action == :system

    ids =
      if system?,
        do: [:features, :data_system, :data_transfer, :instance_backup],
        else: [:branch_settings, :branches, :franchise, :integrations, :system]

    cards =
      for id <- ids,
          entry <- entries,
          entry.id == id,
          id != :data_system or Delivest.Identity.can?(staff, "logs.read"),
          id != :integrations or not Delivest.Identity.can?(staff, "franchise.update"),
          do: home_entry(entry)

    cond do
      params["branch"] && is_nil(branch) ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Permission denied"))
         |> push_navigate(to: ~p"/staff/settings")}

      cards == [] ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Permission denied"))
         |> redirect(to: ~p"/staff/dashboard")}

      true ->
        {:noreply,
         assign(socket,
           settings_scope_branch: branch,
           cards: cards,
           page_title: if(system?, do: gettext("System"), else: gettext("Settings"))
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="settings-home">
      <.settings_cards>
        <.settings_card
          :for={card <- @cards}
          id={"settings-home-#{card.id}"}
          title={card_title(card, @settings_scope_branch)}
          description={description(card.id)}
          icon={card.icon}
          navigate={card.path}
        />
      </.settings_cards>
    </div>
    """
  end

  defp home_entry(%{id: :integrations} = entry),
    do: %{entry | path: ~p"/staff/integrations", label: gettext("Shared connections")}

  defp home_entry(entry), do: entry

  defp card_title(%{id: :branch_settings}, branch),
    do: gettext("Configure %{branch}", branch: branch.name)

  defp card_title(%{id: :instance_backup}, _), do: gettext("Full instance backup")
  defp card_title(card, _), do: card.label

  defp description(:branch_settings),
    do: gettext("Order intake, delivery and payment at this location.")

  defp description(:branches), do: gettext("Choose a location to configure.")

  defp description(:franchise),
    do: gettext("Storefront, customer sign-in and rules for all branches.")

  defp description(:system),
    do: gettext("Capabilities, diagnostics and backups according to your access.")

  defp description(_), do: nil
end
