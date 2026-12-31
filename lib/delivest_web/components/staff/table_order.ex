defmodule DelivestWeb.Staff.TableOrder do
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :name, :string, required: true

  def drag_handle(assigns) do
    ~H"""
    <.button
      id={@id}
      variant="icon"
      type="button"
      class="drag-handle staff-button-sm shrink-0 cursor-grab touch-none active:cursor-grabbing"
      data-move-event={@event}
      title={gettext("Drag to reorder. Press Up or Down to move one place.")}
      aria-label={gettext("Reorder %{name}. Press Up or Down to move one place.", name: @name)}
    ><.icon name="grip-vertical" class="size-4" /></.button>
    """
  end

  def move_payload(rows, id, direction) do
    index = Enum.find_index(rows, &(&1.id == id))
    offset = %{"up" => -1, "down" => 1}[direction]

    if index && offset && (index + offset) in 0..(length(rows) - 1) do
      destination = index + offset
      remaining = List.delete_at(rows, index)
      above = if destination > 0, do: Enum.at(remaining, destination - 1)
      below = Enum.at(remaining, destination)

      %{
        "id" => id,
        "above_id" => above && above.id,
        "below_id" => below && below.id,
        "above_order" => above && above.order,
        "below_order" => below && below.order
      }
    end
  end
end
