defmodule DelivestWeb.Staff.OrderLive.Components.IntakeControls do
  use DelivestWeb, :html

  alias Delivest.{Intake, LocalTime}

  attr :intake, :map, required: true
  attr :branch_id, :string, required: true
  attr :branches, :list, default: []

  def dialog(assigns) do
    assigns =
      assign(assigns,
        pause_form: to_form(%{"duration" => "15"}),
        load_form: to_form(%{"minutes" => "10", "duration" => "30"}),
        branch_options: Enum.map(assigns.branches, &{&1.name, &1.id})
      )

    ~H"""
    <dialog
      id="intake-dialog"
      class="modal"
      aria-labelledby="intake-dialog-title"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <div class="modal-box max-h-[calc(100dvh-2rem)] w-11/12 max-w-2xl overflow-y-auto rounded-box border border-base-300 p-4 sm:p-6">
        <header class="mb-4 flex items-center justify-between gap-3">
          <h2 id="intake-dialog-title" class="text-lg font-semibold">{gettext("Order intake")}</h2>
          <button
            id="intake-close"
            type="button"
            class="btn btn-ghost btn-square btn-sm"
            aria-label={gettext("Close")}
            autofocus
            phx-click={close_intake()}
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </header>

        <div
          :if={@intake.mode != :normal}
          class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-box border border-base-300 bg-base-200 p-3"
        >
          <div id="intake-status" role="status" class="min-w-0">
            <p :if={@intake.mode == :paused} class="font-medium">
              {gettext("Orders are paused until %{time}", time: time(@intake.until, @branch_id))}
            </p>
            <p :if={@intake.mode == :load} class="font-medium">
              {gettext("High load: +%{minutes} min until %{time}",
                minutes: @intake.extra_minutes,
                time: time(@intake.until, @branch_id)
              )}
            </p>
            <p :if={@intake.reason} class="mt-1 break-words text-sm text-base-content/70">
              {@intake.reason}
            </p>
          </div>
          <button id="intake-resume" type="button" phx-click="intake_resume" class="btn btn-sm">
            {gettext("Back to normal")}
          </button>
        </div>

        <div class="grid gap-3 sm:grid-cols-2">
          <.form
            for={@pause_form}
            id="intake-pause-form"
            phx-submit="intake_pause"
            class="flex flex-col gap-2 rounded-box border border-base-300 p-3"
          >
            <h3 class="font-semibold">{gettext("Pause new orders")}</h3>
            <.input
              field={@pause_form[:duration]}
              id="intake-pause-duration"
              type="select"
              label={gettext("Duration")}
              options={
                Enum.map(Intake.pause_minutes(), &{gettext("%{minutes} min", minutes: &1), &1}) ++
                  [{gettext("Until the end of the day"), "end_of_day"}]
              }
            />
            <.input
              field={@pause_form[:reason]}
              id="intake-pause-reason"
              type="text"
              label={gettext("Reason")}
              maxlength="200"
              placeholder={gettext("Reason: no couriers, overload, breakdown")}
            />
            <.input
              :if={@branch_options != []}
              field={@pause_form[:branches]}
              id="intake-pause-branches"
              type="select"
              label={gettext("Also apply to branches")}
              options={@branch_options}
              multiple
              size={Enum.count_until(@branch_options, 3) |> max(2)}
            />
            <button type="submit" class="btn btn-sm btn-error mt-auto w-full">
              {gettext("Stop taking orders")}
            </button>
          </.form>

          <.form
            for={@load_form}
            id="intake-load-form"
            phx-submit="intake_load"
            class="flex flex-col gap-2 rounded-box border border-base-300 p-3"
          >
            <h3 class="font-semibold">{gettext("High load")}</h3>
            <.input
              field={@load_form[:minutes]}
              id="intake-load-minutes"
              type="select"
              label={gettext("Additional preparation time")}
              options={
                Enum.map(Intake.load_minutes(), &{"+#{gettext("%{minutes} min", minutes: &1)}", &1})
              }
            />
            <.input
              field={@load_form[:duration]}
              id="intake-load-duration"
              type="select"
              label={gettext("Duration")}
              options={[
                {gettext("for 30 min"), "30"},
                {gettext("for 1 hour"), "60"},
                {gettext("Until the end of the day"), "end_of_day"}
              ]}
            />
            <.input
              :if={@branch_options != []}
              field={@load_form[:branches]}
              id="intake-load-branches"
              type="select"
              label={gettext("Also apply to branches")}
              options={@branch_options}
              multiple
              size={Enum.count_until(@branch_options, 3) |> max(2)}
            />
            <button type="submit" class="btn btn-sm btn-warning mt-auto w-full">
              {gettext("Increase the time")}
            </button>
          </.form>
        </div>
      </div>
      <button
        type="button"
        class="modal-backdrop"
        aria-label={gettext("Close")}
        phx-click={close_intake()}
      ></button>
    </dialog>
    """
  end

  defp close_intake do
    JS.dispatch("delivest:close-intake", to: "#intake-dialog")
    |> JS.focus(to: "#intake-menu")
  end

  defp time(nil, _branch_id), do: ""
  defp time(at, branch_id), do: Calendar.strftime(LocalTime.local(at, branch_id), "%H:%M")
end
