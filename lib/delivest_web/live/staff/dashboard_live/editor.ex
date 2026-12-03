defmodule DelivestWeb.Staff.DashboardLive.Editor do
  use DelivestWeb, :html

  attr :layout, :map, required: true
  attr :allowed_widgets, :list, required: true
  attr :allowed_actions, :list, required: true
  attr :widget_titles, :map, required: true
  attr :action_titles, :map, required: true

  def catalog(assigns) do
    visible = MapSet.new(Enum.map(assigns.layout.widgets, & &1.id))
    assigns = assign(assigns, :visible, visible)

    ~H"""
    <aside
      id="dashboard-catalog"
      class="dashboard-editor-panel staff-card p-4"
    >
      <div class="mb-4">
        <h2 class="text-lg font-semibold">{gettext("Widgets")}</h2>
        <p class="mt-1 text-sm text-base-content/65">
          {gettext("Drag a card by its handle. Resize it from the lower corner.")}
        </p>
        <p class="mt-1 text-sm text-base-content/65 dashboard-editor-touch-hint">
          {gettext("Use the arrows on cards to change their order.")}
        </p>
        <p class="mt-2 text-xs text-base-content/60">
          {gettext("This layout is shared across all branches. Changes take effect after you save.")}
        </p>
      </div>
      <div class="space-y-4">
        <section aria-label={gettext("Visible widgets")} class="dashboard-editor-list">
          <label :for={id <- @allowed_widgets} class="staff-checkbox-row">
            <input
              id={"dashboard-widget-visible-#{id}"}
              type="checkbox"
              class="staff-checkbox"
              checked={MapSet.member?(@visible, id)}
              phx-click={
                if(MapSet.member?(@visible, id), do: "dashboard_remove", else: "dashboard_add")
              }
              phx-value-id={id}
            />
            <span>{Gettext.gettext(DelivestWeb.Gettext, Map.fetch!(@widget_titles, id))}</span>
          </label>
        </section>
        <section
          :if={@allowed_actions != []}
          id="dashboard-actions-settings"
          class="border-t border-base-200 pt-4"
        >
          <h3 class="text-sm font-semibold">{gettext("Quick actions")}</h3>
          <p class="mb-3 mt-1 text-xs text-base-content/60">
            {gettext("Choose which shortcuts appear on the overview.")}
          </p>
          <div class="flex flex-wrap gap-2">
            <button
              :for={id <- @allowed_actions}
              id={"dashboard-action-#{id}"}
              type="button"
              phx-click="dashboard_action"
              phx-value-id={id}
              aria-pressed={to_string(id in @layout.actions)}
              class={["staff-button", id in @layout.actions && "staff-button-primary"]}
            >
              <.icon name={elem(Map.fetch!(@action_titles, id), 1)} class="size-4" />
              {Gettext.gettext(DelivestWeb.Gettext, elem(Map.fetch!(@action_titles, id), 0))}
            </button>
          </div>
        </section>
      </div>
    </aside>
    """
  end

  attr :item, :map, required: true
  attr :title, :string, required: true

  def widget_controls(assigns) do
    ~H"""
    <div class="dashboard-widget-controls">
      <span
        class="dashboard-drag-handle"
        role="img"
        aria-label={gettext("Drag widget")}
        title={gettext("Drag widget")}
      >⠿</span>
      <span class="min-w-0 flex-1 truncate text-xs font-semibold">{@title}</span>
      <button
        id={"dashboard-move-up-#{@item.id}"}
        type="button"
        phx-click="dashboard_move"
        phx-value-id={@item.id}
        phx-value-direction="up"
        aria-label={gettext("Move up")}
        class="staff-button staff-icon-button staff-button-ghost dashboard-mobile-move"
      ><.icon name="hero-arrow-up" class="size-4" /></button>
      <button
        id={"dashboard-move-down-#{@item.id}"}
        type="button"
        phx-click="dashboard_move"
        phx-value-id={@item.id}
        phx-value-direction="down"
        aria-label={gettext("Move down")}
        class="staff-button staff-icon-button staff-button-ghost dashboard-mobile-move"
      ><.icon name="hero-arrow-down" class="size-4" /></button>
      <button
        id={"dashboard-remove-#{@item.id}"}
        type="button"
        phx-click="dashboard_remove"
        phx-value-id={@item.id}
        aria-label={gettext("Hide widget")}
        class="staff-button staff-icon-button staff-button-ghost"
      ><.icon name="hero-x-mark" class="size-4" /></button>
    </div>
    """
  end
end
