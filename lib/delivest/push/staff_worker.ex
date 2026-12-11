defmodule Delivest.Push.StaffWorker do
  use Oban.Worker,
    queue: :notifications,
    max_attempts: 3,
    unique: [period: 30, keys: [:event, :id], states: [:available, :scheduled]]

  alias Delivest.Push.StaffDispatch

  @events [
    :order_created,
    :order_ready,
    :channel_cancelled,
    :delivery_requested,
    :delivery_assigned
  ]
  @event_names Enum.map(@events, &Atom.to_string/1)
  @event_atoms Map.new(@events, &{Atom.to_string(&1), &1})

  def events, do: @event_names

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"event" => event, "id" => id}}) when event in @event_names,
    do: StaffDispatch.run(Map.fetch!(@event_atoms, event), id)
end
