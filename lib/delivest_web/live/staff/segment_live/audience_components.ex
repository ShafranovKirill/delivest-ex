defmodule DelivestWeb.Staff.SegmentLive.AudienceComponents do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :conditions, :list, required: true
  attr :editable, :boolean, default: false

  def conditions_table(assigns) do
    ~H"""
    <.table
      id={@id}
      rows={Enum.with_index(@conditions)}
      row_id={
        fn {_condition, index} -> if @editable, do: "condition-#{index}", else: "#{@id}-#{index}" end
      }
      empty_title="Условия ещё не добавлены."
    >
      <:col :let={{condition, _index}} label="Показатель">
        {metric_label(condition["metric"])}
      </:col>
      <:col :let={{condition, _index}} label="Сравнение">
        {operator_label(condition["op"])}
      </:col>
      <:col :let={{condition, _index}} label="Значение">{condition_value(condition)}</:col>
      <:action :let={{condition, index}} :if={@editable}>
        <button
          type="button"
          phx-click="remove_condition"
          phx-value-index={index}
          class="staff-button staff-button-ghost staff-icon-button text-error"
          aria-label={"Убрать условие: #{metric_label(condition["metric"])}"}
          title="Убрать условие"
        >
          <.icon name="hero-trash" class="size-4" />
        </button>
      </:action>
    </.table>
    """
  end

  attr :preview, :any, required: true

  def audience_preview(assigns) do
    ~H"""
    <.card id="segment-audience-preview" class="space-y-3 p-4" aria-busy={@preview == :loading}>
      <h3 class="font-semibold">Предпросмотр аудитории</h3>
      <div role="status">
        <%= case @preview do %>
          <% %{count: count} -> %>
            <p class="text-sm staff-muted">Подходит клиентов</p>
            <p id="segment-audience-count" class="text-2xl font-semibold tabular-nums">{count}</p>
          <% :loading -> %>
            <span class="sr-only">Считаем аудиторию…</span>
            <.skeleton class="h-4 w-32" />
            <.skeleton class="mt-2 h-7 w-20" />
          <% :error -> %>
            <p class="text-sm text-error">
              Предпросмотр недоступен. Измените условия, чтобы повторить расчёт.
            </p>
          <% _ -> %>
            <p class="text-sm staff-muted">Укажите охват и заполните хотя бы одно условие.</p>
        <% end %>
      </div>
      <.table
        :if={is_map(@preview) && @preview.clients != []}
        id="segment-audience-sample"
        rows={@preview.clients}
      >
        <:col :let={client} label="Имя">{client.name || client.phone}</:col>
        <:col :let={client} label="Телефон">{client.phone}</:col>
      </.table>
      <p :if={is_map(@preview) && @preview.clients != []} class="text-xs staff-muted">
        Показано до пяти участников по текущим данным.
      </p>
    </.card>
    """
  end

  defp metric_label("days_since_last_order"), do: "Полных суток без покупок"
  defp metric_label("order_count"), do: "Количество заказов"
  defp metric_label("total_spent"), do: "Сумма покупок"
  defp metric_label("avg_check"), do: "Средний чек"
  defp metric_label(_), do: "Показатель"

  defp operator_label(op), do: %{"eq" => "равно", "gte" => "не меньше", "lte" => "не больше"}[op]

  defp condition_value(%{"metric" => metric, "value" => value})
       when metric in ["total_spent", "avg_check"],
       do: "#{Decimal.div(value, 100)} ₽"

  defp condition_value(%{"value" => value}), do: value
end
