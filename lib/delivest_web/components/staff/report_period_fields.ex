defmodule DelivestWeb.Staff.ReportPeriodFields do
  @moduledoc "Shared period preset and custom date controls for staff reports."
  use DelivestWeb, :html

  attr :from_name, :string, required: true
  attr :to_name, :string, required: true
  attr :from_value, :string, required: true
  attr :to_value, :string, required: true
  attr :calendar_id, :string, required: true

  attr :from_id, :string, default: nil
  attr :to_id, :string, default: nil
  attr :from_label, :string, default: nil
  attr :to_label, :string, default: nil
  attr :input_class, :string, default: "staff-input staff-input-sm w-36"

  def date_range_fields(assigns) do
    assigns =
      assigns
      |> assign(:from_id, assigns.from_id || "#{assigns.calendar_id}-from")
      |> assign(:to_id, assigns.to_id || "#{assigns.calendar_id}-to")

    ~H"""
    <div class="contents [&>fieldset]:mb-0 [&>fieldset]:w-auto">
      <.input
        id={@from_id}
        name={@from_name}
        type="date"
        calendar={false}
        aria-label={@from_label || gettext("From")}
        value={@from_value}
        class={@input_class}
      />
      <.input
        id={@to_id}
        name={@to_name}
        type="date"
        calendar={false}
        aria-label={@to_label || gettext("To")}
        value={@to_value}
        class={@input_class}
      />
      <.calendar_control id={@calendar_id} fields={[@from_name, @to_name]} />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :options, :list, required: true
  attr :from_name, :string, required: true
  attr :to_name, :string, required: true
  attr :from_value, :string, required: true
  attr :to_value, :string, required: true
  attr :calendar_id, :string, required: true

  def preset_period_fields(assigns) do
    ~H"""
    <label for={@id} class="text-xs text-base-content/70">{gettext("Period")}</label>
    <.select_control id={@id}>
      <select
        id={@id}
        name={@name}
        aria-label={gettext("Period")}
        class="staff-select staff-select-sm w-56 max-w-full"
      >
        <option :for={{label, value} <- @options} value={value} selected={value == @value}>
          {label}
        </option>
      </select>
    </.select_control>
    <%= if @value == "custom" do %>
      <.date_range_fields
        from_name={@from_name}
        to_name={@to_name}
        from_value={@from_value}
        to_value={@to_value}
        calendar_id={@calendar_id}
      />
    <% end %>
    """
  end
end
