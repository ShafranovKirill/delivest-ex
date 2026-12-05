defmodule DelivestWeb.Staff.MarketingLive.PolicyPreview do
  use DelivestWeb, :html

  attr :preview, :map, required: true

  def result(assigns) do
    ~H"""
    <div
      id="marketing-preview-result"
      class="mt-4 rounded-xl bg-primary/10 p-4 text-sm"
    >
      <%= if @preview.status == :pending do %>
        {gettext("The audience preview is being calculated.")}
      <% else %>
        {gettext("Eligible customers: %{count}", count: @preview.eligible_clients)}. {gettext(
          "Bonus points: %{points}",
          points: @preview.bonus_points || gettext("Not applicable")
        )}. {gettext(
          "SMS cost: unknown (provider unavailable). Calculated: %{time}",
          time: @preview.counted_at
        )}.
      <% end %>
    </div>
    """
  end
end
