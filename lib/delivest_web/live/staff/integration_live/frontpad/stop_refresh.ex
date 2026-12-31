defmodule DelivestWeb.Staff.IntegrationLive.Frontpad.StopRefresh do
  use DelivestWeb, :html

  alias DelivestWeb.Staff.Formatters

  attr :result, :map, default: nil
  attr :state, :any, default: nil
  attr :can_edit, :boolean, required: true

  def stop_sync_panel(assigns) do
    ~H"""
    <section
      id="frontpad-stops"
      data-slot="card"
      class="staff-card bg-base-100 border border-base-300"
    >
      <div class="staff-card-body gap-3 p-4 sm:p-6">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 class="font-bold">{gettext("Stop list from Frontpad")}</h2>
            <p :if={@result} class="text-sm text-base-content/60">
              {gettext("Updated %{time}, products in stop: %{count}",
                time: Formatters.local_datetime(@result.synced_at),
                count: @result.stopped
              )}
            </p>
            <p :if={is_nil(@result)} class="text-sm text-base-content/60">
              {gettext("Not received yet")}
            </p>
            <p
              :if={@state && @state.status in ~w(queued running retrying)}
              id="frontpad-stops-pending"
              class="text-sm text-info"
            >
              Обновление стоп-листа выполняется
            </p>
            <p :if={@state && @state.status == "retrying"} class="text-sm text-warning">
              Frontpad не ответил. Повторяем обновление; последний успешный результат сохранён.
            </p>
            <p
              :if={@state && @state.status == "failed"}
              id="frontpad-stops-error"
              class="text-sm text-error"
            >
              Не удалось обновить стоп-лист Frontpad. Показан последний успешный результат.
            </p>
          </div>
          <.button
            :if={@can_edit}
            variant="outline"
            id="frontpad-sync-stops"
            type="button"
            class="staff-button-sm"
            phx-click="sync_stops"
            disabled={@state && @state.status in ~w(queued running retrying)}
            phx-disable-with={gettext("Loading...")}
          >
            <.icon name="hero-arrow-path" class="size-4" /> {gettext("Update now")}
          </.button>
        </div>

        <div :if={@result && @result.unlinked != []} id="frontpad-stops-unlinked" class="text-sm">
          <p class="font-medium">{gettext("In the Frontpad stop list but not linked to products")}</p>
          <.table id="frontpad-unlinked-stops" rows={@result.unlinked}>
            <:col :let={id} label={gettext("CRM ID")}><code>{id}</code></:col>
          </.table>
        </div>
      </div>
    </section>
    """
  end
end
