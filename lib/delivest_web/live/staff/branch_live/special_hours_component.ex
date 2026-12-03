defmodule DelivestWeb.Staff.BranchLive.SpecialHoursComponent do
  use DelivestWeb, :live_component

  alias Delivest.Identity

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign(:error, nil)
     |> assign(:targets, Identity.list_branch_for_staff(assigns.staff))}
  end

  @impl true
  def handle_event("add", %{"date" => date} = params, socket) do
    attrs = %{
      "enabled" => params["closed"] != "true",
      "open" => params["open"],
      "close" => params["close"],
      "order_until" => params["order_until"]
    }

    result =
      Identity.set_special_day_many(
        socket.assigns.staff,
        socket.assigns.branch,
        params["branches"] || [],
        date,
        attrs
      )

    with {:ok, branch} <- result do
      {:noreply,
       socket |> assign(branch: branch, error: nil) |> push_event("staff:form-saved", %{})}
    else
      {:error, :forbidden} -> {:noreply, assign(socket, error: gettext("Permission denied"))}
      _ -> {:noreply, assign(socket, error: gettext("Check the date and the time"))}
    end
  end

  def handle_event("remove", %{"date" => date}, socket) do
    with {:ok, date} <- Date.from_iso8601(date),
         {:ok, branch} <-
           Identity.remove_special_day(socket.assigns.staff, socket.assigns.branch, date) do
      {:noreply, socket |> assign(branch: branch, error: nil)}
    else
      _ -> {:noreply, assign(socket, error: gettext("Permission denied"))}
    end
  end

  defp days(%{info: %{special_hours: hours}}) when is_map(hours),
    do: hours |> Enum.sort_by(&elem(&1, 0))

  defp days(_branch), do: []

  @impl true
  def render(assigns) do
    ~H"""
    <div id="special-hours" class="space-y-3 rounded-box border border-base-300 p-3">
      <div>
        <h3 class="font-semibold">{gettext("Special days")}</h3>
        <p class="text-sm text-base-content/60">
          {gettext("A holiday or a technical day replaces the weekly schedule for that date.")}
        </p>
      </div>

      <.table
        id="special-hours-days"
        rows={days(@branch)}
        row_id={fn {date, _day} -> "special-day-#{date}" end}
        show_column_chooser={false}
        empty_title={gettext("No records yet")}
      >
        <:col :let={{date, _day}} label={gettext("Date")}>
          <time datetime={date} class="font-medium">{date}</time>
        </:col>
        <:col :let={{_date, day}} label={gettext("Working Hours")}>
          <span :if={day["enabled"]}>
            {day["open"]}–{day["close"]}
            <small :if={day["order_until"]} class="block text-base-content/70">
              {gettext("Accept orders until")} {day["order_until"]}
            </small>
          </span>
          <span :if={!day["enabled"]}>{gettext("Closed")}</span>
        </:col>
        <:action :let={{date, _day}}>
          <.button
            type="button"
            phx-click="remove"
            phx-value-date={date}
            phx-target={@myself}
            class="staff-button staff-button-ghost staff-button-sm"
          >{gettext("Remove")}</.button>
        </:action>
      </.table>

      <form
        id="special-hours-form"
        data-staff-dirty
        phx-submit="add"
        phx-target={@myself}
        class="grid grid-cols-2 items-end gap-2 sm:grid-cols-6"
      >
        <div class="sm:col-span-2 [&>fieldset]:mb-0">
          <.input
            id="special-hours-date"
            type="date"
            name="date"
            value=""
            aria-label={gettext("Day")}
            required
            class="staff-input staff-input-sm w-full"
          />
        </div>
        <.input
          id="special-hours-open"
          type="time"
          name="open"
          value={nil}
          label={gettext("Opening time")}
          class="staff-input staff-input-sm w-full"
        />
        <.input
          id="special-hours-close"
          type="time"
          name="close"
          value={nil}
          label={gettext("Closing time")}
          class="staff-input staff-input-sm w-full"
        />
        <.input
          id="special-hours-order-until"
          type="time"
          name="order_until"
          value={nil}
          label={gettext("Accept orders until")}
          class="staff-input staff-input-sm w-full"
        />
        <.input
          id="special-hours-closed"
          type="checkbox"
          name="closed"
          label={gettext("Closed")}
          checked={false}
          unchecked_value={nil}
          class="staff-checkbox staff-checkbox-sm"
        />
        <fieldset class="col-span-2 sm:col-span-6 flex flex-wrap gap-3 [&>fieldset]:w-auto">
          <legend class="text-sm font-medium">{gettext("Also apply to branches")}</legend>
          <.input
            :for={target <- @targets}
            :if={target.id != @branch.id}
            id={"special-hours-target-#{target.id}"}
            type="checkbox"
            name="branches[]"
            checked={false}
            checked_value={target.id}
            unchecked_value={nil}
            label={target.name}
            class="staff-checkbox staff-checkbox-sm"
          />
        </fieldset>
        <button
          type="submit"
          class="staff-button staff-button-sm staff-button-primary col-span-2 sm:col-span-6"
        >
          {gettext("Add the day")}
        </button>
      </form>
      <p :if={@error} class="text-sm text-error">{@error}</p>
    </div>
    """
  end
end
