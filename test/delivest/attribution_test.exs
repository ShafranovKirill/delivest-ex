defmodule Delivest.AttributionTest do
  use ExUnit.Case, async: false

  defmodule Provider do
    def capture_order(order, opts, as_of_at) do
      send(self(), {:capture, order, opts, as_of_at})
      :ok
    end

    def record_transition(order, from, to) do
      send(self(), {:transition, order, from, to})
      :ok
    end
  end

  setup do
    previous = Application.get_env(:delivest, :attribution_provider)
    Application.put_env(:delivest, :attribution_provider, Provider)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:delivest, :attribution_provider, previous),
        else: Application.delete_env(:delivest, :attribution_provider)
    end)

    :ok
  end

  test "registered provider receives order and the original cutoff" do
    order = %{id: Ecto.UUID.generate()}
    cutoff = DateTime.utc_now()
    assert :ok = Delivest.Attribution.capture_order(order, [analytics_guest_id: "guest"], cutoff)
    assert_received {:capture, ^order, [analytics_guest_id: "guest"], ^cutoff}
  end

  test "registered provider receives every transition without changing its endpoints" do
    order = %{id: Ecto.UUID.generate()}
    assert :ok = Delivest.Attribution.record_transition(order, :accepted, :completed)
    assert_received {:transition, ^order, :accepted, :completed}
  end
end
