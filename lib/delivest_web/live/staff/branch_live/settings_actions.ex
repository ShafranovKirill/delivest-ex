defmodule DelivestWeb.Staff.BranchLive.SettingsActions do
  use DelivestWeb, :html

  attr :target, :any, required: true
  attr :form_id, :string, required: true
  attr :save_id, :string, required: true

  def bar(assigns) do
    ~H"""
    <div hidden data-staff-settings-panel class="branch-settings-bar">
      <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
        <p role="status" aria-atomic="true" class="inline-flex items-center gap-2 text-sm font-medium">
          {gettext("Changed fields")}
          <span
            data-staff-settings-count
            class="inline-flex min-w-6 justify-center rounded-full bg-base-200 px-2 py-0.5 text-xs font-semibold tabular-nums"
          >0</span>
        </p>
        <div class="flex flex-wrap items-center gap-2">
          <button
            id={"#{@form_id}-discard"}
            type="button"
            phx-click="discard"
            phx-target={@target}
            phx-disable-with={gettext("Discard edits")}
            data-staff-settings-discard
            class="staff-button staff-button-ghost"
          >{gettext("Discard edits")}</button>
          <button
            id={@save_id}
            type="submit"
            class="staff-button staff-button-primary"
            phx-disable-with={gettext("Saving...")}
          >{gettext("Save")}</button>
        </div>
      </div>
      <p hidden data-staff-settings-offline role="status" class="mt-2 text-sm text-warning">
        {gettext("No connection")}
      </p>
    </div>
    """
  end
end
