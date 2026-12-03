defmodule DelivestWeb.Staff.LogLive.Components.EventsComponent do
  use DelivestWeb, :html

  alias DelivestWeb.Staff.LogLive.EventText
  alias DelivestWeb.Staff.OrderLive.OrderHelpers

  attr :events, :any, required: true
  attr :branches, :map, default: %{}
  attr :actor_path, :any, required: true
  attr :meta, :any, required: true
  attr :staff_id, :string, required: true

  def render_events(assigns) do
    ~H"""
    <.table
      id="audit-events"
      rows={@events}
      staff_id={@staff_id}
      list_id="staff-audit-events"
      meta={@meta}
      empty_title={gettext("No audit events")}
    >
      <:col :let={{_id, event}} label={gettext("Time")}>
        <span class="font-mono text-xs whitespace-nowrap">
          {OrderHelpers.local_datetime(event.inserted_at)}
        </span>
      </:col>
      <:col :let={{_id, event}} label={gettext("Who")}>
        <.link
          :if={event.actor_type == :staff and event.actor_id}
          patch={@actor_path.(event.actor_id)}
          class={[
            "staff-badge staff-badge-sm whitespace-nowrap hover:underline",
            actor_class(event.actor_type)
          ]}
          title={gettext("Show events of this employee")}
        >
          {EventText.actor(event)}
        </.link>
        <span
          :if={!(event.actor_type == :staff and event.actor_id)}
          class={["staff-badge staff-badge-sm whitespace-nowrap", actor_class(event.actor_type)]}
        >
          {EventText.actor(event)}
        </span>
      </:col>
      <:col :let={{_id, event}} label={gettext("What happened")}>
        <details class="text-left text-sm">
          <summary class="cursor-pointer">{EventText.describe(event)}</summary>
          <dl class="mt-2 grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-1 text-xs text-base-content/70">
            <dt>{gettext("Event")}</dt>
            <dd class="break-all font-mono">{event.action}</dd>
            <dt :if={event.subject_label}>{gettext("Object")}</dt>
            <dd :if={event.subject_label} class="whitespace-normal break-words">
              {event.subject_label}
            </dd>
          </dl>
        </details>
      </:col>
      <:col :let={{_id, event}} label={gettext("Branch")} secondary>
        <span class="text-xs text-base-content/70 whitespace-nowrap">
          {event.branch_name || Map.get(@branches, event.branch_id, "—")}
        </span>
      </:col>
    </.table>
    """
  end

  defp actor_class(:staff), do: "staff-badge-primary staff-badge-soft"
  defp actor_class(:client), do: "staff-badge-success staff-badge-soft"
  defp actor_class(:guest), do: "staff-badge-ghost"
  defp actor_class(:system), do: "staff-badge-neutral staff-badge-soft"
end
