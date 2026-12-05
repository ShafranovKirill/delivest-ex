defmodule DelivestWeb.Staff.Formatters do
  @moduledoc "Staff display formats for money and local timestamps."

  defdelegate money(amount), to: Delivest.Money, as: :format

  def local_datetime(nil), do: "—"

  def local_datetime(%DateTime{} = dt) do
    dt
    |> DateTime.shift_zone!(Delivest.LocalTime.timezone())
    |> Calendar.strftime("%d.%m.%Y %H:%M")
  end

  def order_time(%DateTime{} = dt, branch_id) do
    order_time_in_zone(dt, Delivest.LocalTime.timezone(branch_id))
  end

  def order_time_in_zone(%DateTime{} = dt, timezone) do
    local = DateTime.shift_zone!(dt, timezone)
    today = Delivest.LocalTime.today(timezone)
    format = if DateTime.to_date(local) == today, do: "%H:%M", else: "%d.%m.%Y %H:%M"
    Calendar.strftime(local, format)
  end

  def local_time(%DateTime{} = dt) do
    dt |> DateTime.shift_zone!(Delivest.LocalTime.timezone()) |> Calendar.strftime("%H:%M")
  end

  def local_time(%DateTime{} = dt, timezone) do
    dt
    |> DateTime.shift_zone!(timezone || Delivest.LocalTime.timezone())
    |> Calendar.strftime("%H:%M")
  end
end
