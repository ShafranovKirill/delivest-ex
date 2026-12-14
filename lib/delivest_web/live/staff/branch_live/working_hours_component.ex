defmodule DelivestWeb.Staff.BranchLive.WorkingHoursComponent do
  use DelivestWeb, :live_component

  defp weekdays do
    [
      {:monday, gettext("Monday")},
      {:tuesday, gettext("Tuesday")},
      {:wednesday, gettext("Wednesday")},
      {:thursday, gettext("Thursday")},
      {:friday, gettext("Friday")},
      {:saturday, gettext("Saturday")},
      {:sunday, gettext("Sunday")}
    ]
  end

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(:working_hours, assigns.working_hours || %{})
     |> assign(:days, weekdays())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-3">
      <p class="text-sm text-base-content/70">
        {gettext("Set the usual opening hours for each day of the week.")}
      </p>
      <p class="text-sm text-base-content/70">
        {gettext("If set, the order deadline takes precedence over closing and delivery time.")}
      </p>
      <.table id="weekly-working-hours" rows={@days} show_column_chooser={false}>
        <:col :let={{_day, label}} label={gettext("Day")}>
          <span class="font-medium">{label}</span>
        </:col>
        <:col
          :let={{day, label}}
          :for={
            {field, heading} <- [
              {:open, gettext("Opening time")},
              {:close, gettext("Closing time")},
              {:order_until, gettext("Accept orders until")}
            ]
          }
          label={heading}
        >
          <div class="[&_label]:mb-1 [&_label]:text-xs [&>fieldset]:m-0 sm:[&_label]:sr-only">
            <.input
              id={"working-hours-#{day}-#{field}"}
              type="time"
              label={heading}
              aria-label={"#{label} · #{heading}"}
              name={"branch_form[working_hours][#{day}][#{field}]"}
              value={day_value(@working_hours, day, field)}
              class="staff-input staff-input-sm w-full"
            />
          </div>
        </:col>
        <:col :let={{day, day_label}} label={gettext("Active")}>
          <% enabled = day_value(@working_hours, day, :enabled) || false %>
          <.input
            id={"working-hours-#{day}-enabled"}
            name={"branch_form[working_hours][#{day}][enabled]"}
            type="checkbox"
            role="switch"
            checked={enabled}
            label={if enabled, do: gettext("Working day"), else: gettext("Day off")}
            aria-label={"#{day_label} · #{gettext("Working day")}"}
            class="staff-switch staff-switch-sm"
          />
        </:col>
      </.table>
    </div>
    """
  end

  defp day_value(hours, day, field) do
    schedule = Map.get(hours, day) || Map.get(hours, Atom.to_string(day)) || %{}
    Map.get(schedule, field) || Map.get(schedule, Atom.to_string(field))
  end
end
