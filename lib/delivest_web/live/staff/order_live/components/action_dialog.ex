defmodule DelivestWeb.Staff.OrderLive.Components.ActionDialog do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :error, :string, default: nil
  attr :dismiss, :string, required: true
  attr :confirm, :string, default: nil
  attr :confirm_label, :string, default: nil
  slot :inner_block

  def action_dialog(assigns) do
    ~H"""
    <dialog
      id={@id}
      role="alertdialog"
      aria-labelledby={"#{@id}-title"}
      aria-describedby={@description && "#{@id}-description"}
      data-dismiss-event={@dismiss}
      phx-hook="FoundationDialog"
      phx-mounted={JS.ignore_attributes("open")}
      class="staff-dialog"
    >
      <div class="staff-dialog-content space-y-3 border border-base-300">
        <h2 id={"#{@id}-title"} class="text-lg font-semibold">{@title}</h2>
        <p :if={@description} id={"#{@id}-description"} class="text-sm text-base-content/75">
          {@description}
        </p>
        <p :if={@error} role="alert" class="staff-alert staff-alert-error">{@error}</p>
        {render_slot(@inner_block)}
        <div :if={@confirm} class="staff-dialog-footer">
          <button
            type="button"
            data-dialog-dismiss
            phx-click={@dismiss}
            autofocus
            class="staff-button staff-button-outline staff-button-sm"
          >
            {gettext("Cancel")}
          </button>
          <button
            type="button"
            phx-click={@confirm}
            phx-disable-with={gettext("Saving…")}
            class="staff-button staff-button-danger staff-button-sm"
          >{@confirm_label}</button>
        </div>
      </div>
    </dialog>
    """
  end
end
