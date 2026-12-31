defmodule DelivestWeb.Staff.OrderLive.Components.RevertStatusModal do
  use DelivestWeb, :html

  alias Delivest.Oms.Order

  alias DelivestWeb.Staff.OrderLive.Components.ActionDialog
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :request, :map, required: true
  attr :error, :string, default: nil

  def revert_status_modal(assigns) do
    ~H"""
    <ActionDialog.action_dialog
      id="revert-status-modal"
      title={
        gettext("Revert the status of order #%{number}", number: Order.short_number(@request.order))
      }
      description={"Новый статус — #{OrderHelpers.status_label(@request.transition.from)}. Причина сохранится в истории и журнале."}
      error={@error}
      dismiss="dismiss_revert"
    >
      <.form
        for={%{}}
        as={:revert}
        id="revert-status-form"
        data-staff-dirty
        phx-submit="confirm_revert"
        class="space-y-3 pt-3"
      >
        <textarea
          name="revert[reason]"
          rows="3"
          maxlength="300"
          required
          placeholder={gettext("Why is the status reverted?")}
          class="staff-textarea w-full"
        ></textarea>
        <div class="staff-dialog-footer">
          <.button
            variant="outline"
            type="button"
            class="staff-button-sm"
            phx-click="dismiss_revert"
            autofocus
          >
            {gettext("Keep the status")}
          </.button>
          <.button
            variant="outline"
            type="submit"
            class="staff-button-warning staff-button-sm"
            phx-disable-with={gettext("Saving…")}
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> {gettext("Revert")}
          </.button>
        </div>
      </.form>
    </ActionDialog.action_dialog>
    """
  end
end
