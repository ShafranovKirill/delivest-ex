defmodule DelivestWeb.Staff.BranchLive.PreorderPreview do
  @moduledoc false

  use Phoenix.Component
  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.Identity.Branch.{BranchInfo, FulfillmentSettings}
  alias Delivest.LocalTime
  alias Delivest.Oms.OrderTiming
  alias Delivest.Oms.Orders.ScheduleGuard
  alias Ecto.Changeset

  attr :branch, :map, required: true
  attr :form, :any, required: true
  attr :intake, :map, required: true

  attr :refresh_at, DateTime,
    required: true,
    doc: "Triggers a new calculation when the clock ticks."

  def preview(assigns) do
    settings = Changeset.get_embed(assigns.form.source, :fulfillment)

    {state, dates} = preview_dates(assigns.branch, settings, assigns.intake)
    {dates, remaining} = Enum.split(dates, 3)

    assigns =
      assign(assigns,
        state: state,
        dates: dates,
        remaining: remaining,
        zone: LocalTime.timezone(assigns.branch.info)
      )

    ~H"""
    <section
      id="branch-preorder-preview"
      data-state={@state}
      aria-labelledby="branch-preorder-preview-title"
      class="space-y-3 rounded-box border border-base-300 bg-base-100 p-4"
    >
      <h3 id="branch-preorder-preview-title" class="text-sm font-semibold">
        {dgettext("branch_preorders", "Available preorder dates")}
      </h3>
      <div aria-live="polite">
        <p :if={@state != :available} class="text-sm text-base-content/70">
          {status_message(@state)}
        </p>
        <p :if={@state == :available} class="text-sm text-base-content/70">
          {dgettext("branch_preorders", "First available times in %{zone} using branch defaults.",
            zone: @zone
          )}
          {dgettext("branch_preorders", "Items and delivery zone may change these times.")}
        </p>
      </div>
      <.date_list :if={@dates != []} dates={@dates} />
      <details :if={@remaining != []} class="text-sm">
        <summary class="cursor-pointer rounded-sm py-2 font-medium text-primary">
          {dgettext("branch_preorders", "Show remaining dates (%{count})", count: length(@remaining))}
        </summary>
        <.date_list dates={@remaining} />
      </details>
    </section>
    """
  end

  attr :dates, :list, required: true

  defp date_list(assigns) do
    ~H"""
    <ul class="divide-y divide-base-300/70">
      <li
        :for={{date, times} <- @dates}
        data-date={Date.to_iso8601(date)}
        class="flex flex-wrap items-baseline gap-x-4 gap-y-1 py-2 text-sm"
      >
        <time datetime={Date.to_iso8601(date)} class="shrink-0 font-semibold tabular-nums">
          {Calendar.strftime(date, "%d.%m.%Y")}
        </time>
        <ul class="flex flex-wrap gap-x-4 gap-y-1">
          <li :for={{method, at} <- times} class="whitespace-nowrap">
            <span class="text-base-content/70">{method_label(method)}</span>
            <time datetime={DateTime.to_iso8601(at)} data-method={method} class="tabular-nums">
              {Calendar.strftime(at, "%H:%M")}
            </time>
          </li>
        </ul>
      </li>
    </ul>
    """
  end

  defp preview_dates(branch, %Changeset{} = changeset, intake) do
    settings = Changeset.apply_changes(changeset)
    now = DateTime.utc_now(:second)

    cond do
      paused?(intake, now) ->
        {:paused, []}

      !settings.preorder_enabled ->
        {:disabled, []}

      not changeset.valid? ->
        {:invalid, []}

      true ->
        info = %{(branch.info || %BranchInfo{}) | fulfillment: settings}

        leads =
          for method <- FulfillmentSettings.enabled(settings),
              estimate = OrderTiming.estimate(branch.id, method, [], nil, now),
              do: {method, estimate.total_minutes}

        case ScheduleGuard.preorder_dates(info, now, leads) do
          [] -> {:unavailable, []}
          dates -> {:available, dates}
        end
    end
  end

  defp preview_dates(_branch, _settings, _intake), do: {:invalid, []}

  defp paused?(%{mode: :paused, until: %DateTime{} = until}, now), do: DateTime.after?(until, now)
  defp paused?(_intake, _now), do: false

  defp status_message(:invalid),
    do: dgettext("branch_preorders", "Correct the preorder settings to preview dates.")

  defp status_message(:paused),
    do: dgettext("branch_preorders", "Order intake is paused. No preorder dates are available.")

  defp status_message(:disabled), do: dgettext("branch_preorders", "Preorders are disabled.")

  defp status_message(:unavailable),
    do: dgettext("branch_preorders", "No dates match the current settings.")

  defp method_label(:delivery), do: dgettext("branch_preorders", "Delivery")
  defp method_label(:pickup), do: dgettext("branch_preorders", "Pickup")
  defp method_label(:dine_in), do: dgettext("branch_preorders", "Dine-in")
end
