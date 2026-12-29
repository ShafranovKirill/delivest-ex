defmodule DelivestWeb.Staff.SettingsComponents do
  use DelivestWeb, :html

  import DelivestWeb.CoreComponents, only: [icon: 1]
  alias DelivestWeb.Staff.SubsectionNavigation

  @settings_card_class "staff-card bg-base-100 border border-base-300 hover:border-primary transition-colors"

  attr :staff, :any, required: true
  attr :branches, :list, required: true
  attr :selected, :any, default: nil
  attr :current_path, :string, default: nil
  attr :scope_branch, :any, default: nil
  attr :return_source, :string, default: nil
  attr :variant, :atom, default: :horizontal, values: [:horizontal, :sidebar, :content]
  attr :id_prefix, :string, default: ""

  def settings_navigation(assigns) do
    branch = Enum.find(assigns.branches, &(&1.id == assigns.selected))

    path =
      assigns.current_path ||
        if(branch, do: "/staff/branches/#{branch.slug}/edit", else: "/staff/franchise")

    entries = DelivestWeb.StaffNav.settings_entries(assigns.staff, branch)

    active_id =
      case DelivestWeb.StaffNav.active_setting(path) do
        :data_system ->
          :system

        :integrations ->
          cond do
            String.starts_with?(path, "/staff/b/") and
                not DelivestWeb.StaffHeader.shared_integration?(path) ->
              :branches

            Enum.any?(entries, &(&1.id == :franchise)) ->
              :franchise

            true ->
              :settings
          end

        id ->
          id
      end

    entries =
      entries
      |> Enum.filter(&(&1.id in [:settings, :branches, :franchise, :system]))
      |> Enum.map(fn entry ->
        %{
          id: "#{assigns.id_prefix}settings-nav-#{entry.id}",
          path:
            DelivestWeb.StaffBranchPath.contextual_navigation_path(
              entry.path,
              assigns.scope_branch,
              assigns.return_source
            ),
          label: if(entry.id == :settings, do: gettext("All settings"), else: entry.label),
          active: entry.id == active_id
        }
      end)

    assigns = assign(assigns, entries: entries)

    ~H"""
    <SubsectionNavigation.subsection_navigation
      id={"#{@id_prefix}settings-navigation"}
      label={gettext("Settings")}
      entries={@entries}
      sidebar={@variant == :sidebar or @id_prefix == "sidebar-"}
      content={@variant == :content}
    />
    """
  end

  slot :inner_block, required: true

  def settings_cards(assigns) do
    ~H"""
    <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, required: true
  attr :navigate, :string, default: nil
  attr :on_click, Phoenix.LiveView.JS, default: nil
  attr :dialog_id, :string, default: nil
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, default: nil

  def settings_card(assigns) do
    assigns = assign(assigns, :card_class, @settings_card_class)

    ~H"""
    <.link
      :if={@navigate}
      id={@id}
      navigate={@navigate}
      class={@card_class}
    >
      <.settings_card_body icon={@icon} title={@title} description={@description} />
    </.link>
    <button
      :if={@on_click}
      id={@id}
      type="button"
      phx-click={@on_click}
      aria-haspopup={@dialog_id && "dialog"}
      aria-controls={@dialog_id}
      class={[@card_class, "cursor-pointer text-left"]}
    >
      <.settings_card_body icon={@icon} title={@title} description={@description} />
    </button>
    """
  end

  defp settings_card_body(assigns) do
    ~H"""
    <span class="staff-card-body flex-row items-start gap-3">
      <span class="bg-primary/10 text-primary rounded-field p-2 shrink-0">
        <.icon name={@icon} class="size-5" />
      </span>
      <span class="min-w-0 space-y-1">
        <span class="block font-bold">{@title}</span>
        <span :if={@description} class="block text-sm text-base-content/60">{@description}</span>
      </span>
    </span>
    """
  end
end
