defmodule DelivestWeb.Staff.Disclosure do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :class, :any, default: nil
  attr :open, :boolean, default: false
  slot :title, required: true
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <details id={@id} class={["staff-disclosure", @class]} open={@open}>
      <summary class="staff-disclosure-trigger">
        <span class="min-w-0">{render_slot(@title)}</span>
        <.icon name="hero-chevron-down" class="staff-disclosure-chevron size-4" />
      </summary>
      <div class="staff-disclosure-content">{render_slot(@inner_block)}</div>
    </details>
    """
  end
end
