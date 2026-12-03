defmodule DelivestWeb.Staff.Confirmation do
  use Phoenix.Component
  use Gettext, backend: DelivestWeb.Gettext
  alias Phoenix.LiveView.JS

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :message, :string, required: true
  attr :action, :string, required: true
  attr :pending_label, :string, default: nil
  attr :focus_return_id, :string, default: nil
  attr :cancel, :string, default: nil
  attr :role, :string, default: "dialog", values: ~w(dialog alertdialog)
  attr :danger, :boolean, default: true
  attr :pending, :boolean, default: false
  attr :stay_event, :any, default: "stay"
  attr :action_event, :any, default: "discard"
  attr :target, :any, default: nil

  attr :backdrop_dismiss, :boolean, default: false
  attr :local_prompt, :boolean, default: false

  def dialog(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="FoundationDialog"
      data-confirm-module="/assets/js/staff_panels.js"
      data-local-prompt={@local_prompt}
      phx-update={@local_prompt && "ignore"}
      data-focus-return-id={@focus_return_id}
      data-pending={to_string(@pending)}
      data-danger={to_string(@danger)}
      data-backdrop-dismiss={@backdrop_dismiss && "true"}
    >
      <dialog
        id={"#{@id}-native"}
        role={@role}
        aria-modal="true"
        aria-labelledby={"#{@id}-title"}
        aria-describedby={"#{@id}-message"}
        class="staff-dialog"
        phx-mounted={JS.ignore_attributes("open")}
      >
        <div class="staff-dialog-content">
          <h2 id={"#{@id}-title"} class="text-lg font-semibold">{@title}</h2>
          <p id={"#{@id}-message"} class="my-4 whitespace-pre-line">{@message}</p>
          <div class="staff-dialog-footer">
            <button
              type="button"
              autofocus
              data-dialog-dismiss
              phx-click={@stay_event}
              phx-target={@target}
              class="staff-button staff-button-ghost"
            >
              {@cancel || gettext("Stay")}
            </button>
            <button
              type="button"
              data-dialog-confirm
              phx-click={@action_event}
              phx-target={@target}
              phx-disable-with={@pending_label || @action}
              disabled={@pending}
              class={[
                "staff-button",
                if(@danger, do: "staff-button-danger", else: "staff-button-primary")
              ]}
            >{@action}</button>
          </div>
        </div>
        <button
          :if={@backdrop_dismiss}
          type="button"
          tabindex="-1"
          class="staff-dialog-overlay"
          aria-label={gettext("Close")}
          phx-click={@stay_event}
          phx-target={@target}
        />
      </dialog>
      <div id={"#{@id}-react"} phx-update="ignore" data-confirm-root></div>
    </div>
    """
  end
end
