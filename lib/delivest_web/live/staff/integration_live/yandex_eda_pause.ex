defmodule DelivestWeb.Staff.IntegrationLive.YandexEdaPause do
  use DelivestWeb, :html

  import DelivestWeb.Staff.FoundationComponents, only: [state_notice: 1]

  attr :pauses, Phoenix.LiveView.AsyncResult, required: true
  attr :can_edit, :boolean, required: true
  attr :dialog_open, :boolean, required: true
  attr :error, :string, default: nil

  def pause(assigns) do
    ~H"""
    <section
      id="yandex-eda-pause"
      class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
    >
      <div>
        <h2 class="font-bold">{gettext("Pause in Yandex Eda")}</h2>
        <p class="text-sm text-base-content/60">
          {gettext("Yandex stops taking orders for the branch until the pause ends or is lifted.")}
        </p>
      </div>

      <.async_result :let={pauses} assign={@pauses}>
        <:loading>
          <.state_notice id="yandex-eda-pause-loading" title={gettext("Loading...")} kind={:loading} />
        </:loading>
        <:failed>
          <.state_notice
            id="yandex-eda-pause-error"
            title={gettext("Yandex did not return the pauses")}
            kind={:error}
          />
        </:failed>

        <.state_notice
          :if={pauses == []}
          id="yandex-eda-pause-empty"
          title={gettext("No active pauses")}
          kind={:empty}
        />

        <ul :if={pauses != []} class="divide-y divide-base-300">
          <li
            :for={pause <- pauses}
            id={"yandex-eda-pause-#{pause.id}"}
            class="flex items-center justify-between gap-3 py-2"
          >
            <div class="min-w-0 text-sm">
              <div class="font-medium">
                {period(pause)}
              </div>
              <div :if={pause.message || pause.source} class="truncate text-base-content/60">
                {Enum.reject([pause.source, pause.message], &is_nil/1) |> Enum.join(" · ")}
              </div>
            </div>
            <button
              :if={@can_edit and pause.cancelable}
              type="button"
              class="staff-button staff-button-sm"
              phx-click="resume"
              phx-value-id={pause.id}
            >
              {gettext("Lift")}
            </button>
          </li>
        </ul>
      </.async_result>

      <button
        :if={@can_edit}
        id="yandex-eda-open-pause"
        type="button"
        phx-click="open_pause"
        class="staff-button staff-button-outline"
      >
        <.icon name="hero-pause" class="size-4" /> {gettext("Pause")}
      </button>
      <dialog
        :if={@can_edit and @dialog_open}
        id="yandex-eda-pause-dialog"
        aria-labelledby="yandex-eda-pause-title"
        phx-mounted={JS.ignore_attributes("open") |> JS.dispatch("staff:open-dialog")}
        class="staff-confirm"
      >
        <div data-slot="dialog-content" class="staff-card w-full max-w-md space-y-4 p-5">
          <h3 id="yandex-eda-pause-title" class="text-lg font-semibold">
            {gettext("Pause in Yandex Eda")}
          </h3>
          <p class="text-sm text-base-content/70">
            {gettext("Yandex stops taking orders for the branch until the pause ends or is lifted.")}
          </p>
          <p :if={@error} role="alert" class="text-sm text-error">{@error}</p>
          <form id="yandex-eda-pause-form" phx-submit="pause" class="space-y-3">
            <.input
              id="yandex-eda-pause-duration"
              name="minutes"
              type="select"
              label={gettext("Duration")}
              value="30"
              options={duration_options()}
            />
            <.input
              id="yandex-eda-pause-reason"
              name="tag"
              type="select"
              label={gettext("Reason")}
              value="too_busy"
              options={[
                {gettext("Too busy"), "too_busy"},
                {gettext("Technical problem"), "technical_problem"}
              ]}
            />
            <div class="flex flex-wrap justify-end gap-2">
              <button
                type="button"
                phx-click="close_pause"
                data-staff-dialog-cancel
                class="staff-button staff-button-outline"
              >
                {gettext("Cancel")}
              </button>
              <button
                type="submit"
                class="staff-button staff-button-warning"
                phx-disable-with={gettext("Saving...")}
              >
                {gettext("Pause")}
              </button>
            </div>
          </form>
        </div>
      </dialog>
    </section>
    """
  end

  defp duration_options do
    [
      {gettext("15 minutes"), "15"},
      {gettext("30 minutes"), "30"},
      {gettext("1 hour"), "60"},
      {gettext("2 hours"), "120"},
      {gettext("4 hours"), "240"},
      {gettext("Until lifted"), ""}
    ]
  end

  defp period(%{from: from, to: nil}), do: gettext("Since %{from}", from: time(from))

  defp period(%{from: from, to: to}),
    do: gettext("%{from} – %{to}", from: time(from), to: time(to))

  defp time(nil), do: "—"
  defp time(datetime), do: Calendar.strftime(datetime, "%d.%m %H:%M")
end
