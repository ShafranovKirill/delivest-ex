defmodule DelivestWeb.Staff.BranchLive.IntakeControls do
  use DelivestWeb, :html

  alias Delivest.{Identity, Intake, LocalTime}
  alias Delivest.Integrations.YandexEda

  def yandex_channel_path(staff, branch) do
    if Identity.can?(staff, "integrations.read") and Identity.can?(staff, "stops.update") and
         YandexEda.get_branch_settings(branch.id).enabled and YandexEda.push_available?() do
      ~p"/staff/b/#{branch.slug}/integrations/yandex-eda" <> "#yandex-eda-pause"
    end
  end

  attr :intake, :map, required: true
  attr :branch_id, :string, required: true
  attr :manageable, :boolean, required: true

  def popover(assigns) do
    ~H"""
    <details
      id="intake-popover"
      class="staff-popover-anchor staff-popover-anchor-end"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary
        id="intake-menu"
        class={[
          "staff-button staff-button-sm staff-button-outline",
          @intake.mode == :paused && "text-error",
          @intake.mode == :load && "text-warning"
        ]}
        aria-label={gettext("Order intake")}
      >
        <.icon name="hero-adjustments-horizontal" class="size-4" />
        {mode_label(@intake, @branch_id)}
      </summary>
      <div class="staff-popover-content z-30 mt-2 w-64 max-w-[calc(100vw-2rem)] space-y-2 rounded-box border border-base-300 bg-base-100 p-3 text-sm shadow-lg">
        <p class="font-semibold">{gettext("Order intake")}</p>
        <p>{mode_label(@intake, @branch_id)}</p>
        <p :if={@intake.reason} class="break-words text-base-content/70">{@intake.reason}</p>
        <.button
          :if={@manageable}
          variant="outline"
          type="button"
          class="staff-button-sm"
          phx-click={
            JS.remove_attribute("open", to: "#intake-popover")
            |> JS.dispatch("delivest:show-intake", to: "#intake-dialog")
          }
        >{gettext("Change")}</.button>
      </div>
    </details>
    """
  end

  attr :intake, :map, required: true
  attr :branch_id, :string, required: true
  attr :branches, :list, default: []
  attr :branch, :map, required: true
  attr :yandex_channel_path, :string, default: nil
  attr :error, :string, default: nil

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
      class="staff-dialog"
      aria-labelledby="intake-dialog-title"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <div class="staff-dialog-content max-h-[calc(100dvh-2rem)] w-11/12 max-w-2xl overflow-y-auto rounded-box border border-base-300 p-4 sm:p-6">
        <header class="mb-4 flex items-center justify-between gap-3">
          <h2 id="intake-dialog-title" class="text-lg font-semibold">{gettext("Order intake")}</h2>
          <.button
            variant="icon"
            id="intake-close"
            type="button"
            class="staff-button-sm"
            aria-label={gettext("Close")}
            autofocus
            phx-click={close_intake()}
          >
            <.icon name="hero-x-mark" class="size-5" />
          </.button>
        </header>
        <p class="mb-2 text-sm text-base-content/75">
          {gettext("Branch")} · <strong>{@branch.name}</strong>
        </p>
        <.link
          :if={@yandex_channel_path}
          id="intake-yandex-eda-pause"
          navigate={@yandex_channel_path}
          class="staff-link staff-link-primary mb-3 inline-block"
        >{gettext("Pause in Yandex Eda")}</.link>
        <p :if={@error} role="alert" class="staff-alert staff-alert-error mb-3">{@error}</p>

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
          <.button
            variant="outline"
            id="intake-resume"
            type="button"
            phx-click="intake_resume"
            class="staff-button-sm"
            phx-disable-with={gettext("Saving…")}
          >
            {gettext("Back to normal")}
          </.button>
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
            <.button
              variant="danger"
              type="submit"
              class="staff-button-sm mt-auto w-full"
              phx-disable-with={gettext("Saving…")}
            >
              {gettext("Stop taking orders")}
            </.button>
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
            <.button
              variant="outline"
              type="submit"
              class="staff-button-sm staff-button-warning mt-auto w-full"
              phx-disable-with={gettext("Saving…")}
            >
              {gettext("Increase the time")}
            </.button>
          </.form>
        </div>
      </div>
      <button
        type="button"
        class="staff-dialog-overlay"
        aria-label={gettext("Close")}
        phx-click={close_intake()}
      ></button>
    </dialog>
    """
  end

  def change_intake(socket, event, params, branch) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    case change(staff, branch, event, params) do
      {:ok, _} ->
        {:noreply, Phoenix.Component.assign(socket, :intake, Intake.status(branch.id))}

      {:error, :forbidden} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, gettext("Permission denied"))}

      _ ->
        {:noreply,
         Phoenix.LiveView.put_flash(socket, :error, gettext("Failed to update the order"))}
    end
  end

  defp change(staff, branch, "intake_pause", %{"duration" => duration} = params) do
    with {:ok, duration} <- duration(duration),
         reason = params["reason"],
         true <- is_nil(reason) or is_binary(reason) do
      Intake.pause_many(staff, branch, params["branches"] || [], duration, reason)
    end
  end

  defp change(
         staff,
         branch,
         "intake_load",
         %{"minutes" => minutes, "duration" => duration} = params
       ) do
    with {:ok, minutes} <- minutes(minutes), {:ok, duration} <- duration(duration) do
      Intake.start_load_many(staff, branch, params["branches"] || [], minutes, duration)
    end
  end

  defp change(staff, branch, "intake_resume", _), do: Intake.resume(staff, branch)
  defp change(_, _, _, _), do: {:error, :invalid}
  defp duration("end_of_day"), do: {:ok, :end_of_day}
  defp duration(value), do: minutes(value)

  defp minutes(value) when is_binary(value) do
    case Integer.parse(value) do
      {minutes, ""} -> {:ok, minutes}
      _ -> :error
    end
  end

  defp minutes(_), do: :error

  def mode_label(%{mode: :paused, until: until}, branch_id),
    do: gettext("Orders are paused until %{time}", time: time(until, branch_id))

  def mode_label(%{mode: :load, extra_minutes: extra_minutes, until: until}, branch_id),
    do:
      gettext("High load: +%{minutes} min until %{time}",
        minutes: extra_minutes,
        time: time(until, branch_id)
      )

  def mode_label(_intake, _branch_id), do: gettext("Open for orders")

  defp close_intake do
    JS.dispatch("delivest:close-intake", to: "#intake-dialog")
    |> JS.focus(to: "#intake-menu")
  end

  defp time(nil, _branch_id), do: ""
  defp time(at, branch_id), do: Calendar.strftime(LocalTime.local(at, branch_id), "%H:%M")
end
