defmodule Delivest.Push.QueueRecoveryTest do
  use Delivest.DataCase, async: false

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Events.{DeliverWorker, Delivery, Event}
  alias Delivest.Push.{NoteWorker, StaffWorker, Worker}
  alias Delivest.{Oms, Push, PushClient}

  # Oban's engine callback reproduces a returned insertion error, rather than
  # a database exception, as in the original audit regression.
  def insert_job(_conf, changeset, _opts) do
    send(self(), {:queue_rejected, Ecto.Changeset.get_field(changeset, :queue)})
    {:error, Ecto.Changeset.add_error(changeset, :queue, "audit simulated rejection")}
  end

  test "a subscribed web order retains one notification after enqueue rejection and redelivery" do
    branch = insert(:branch, is_active: true)
    order = order_fixture(branch.id)
    {:ok, _subscription} = Push.subscribe(order, PushClient.subscription_attrs(PushClient.new()))
    deliver_events()

    {:ok, changed} = Oms.advance_order(order, :preparing, :system)
    event = Repo.get_by!(Event, aggregate_id: changed.id, type: "order.status_changed")

    assert_recoverable(event, Worker, %{"order_id" => order.id})
    assert Repo.reload!(changed).status == :preparing
  end

  test "a staff notification retains its outbox delivery after enqueue rejection" do
    branch = insert(:branch, is_active: true)
    order = order_fixture(branch.id)
    event = Repo.get_by!(Event, aggregate_id: order.id, type: "order.created")

    assert_recoverable(event, StaffWorker, %{"event" => "order_created", "id" => order.id})
    assert Repo.reload!(order).status == :created
  end

  test "notes report returned enqueue errors and an unsubscribed status change needs no job" do
    branch = insert(:branch, is_active: true)
    order = order_fixture(branch.id)

    rejecting_insert(fn ->
      assert :ok = Push.order_changed(order)
      refute_received {:queue_rejected, _queue}

      assert {:error, {:push_not_enqueued, %Ecto.Changeset{}}} =
               Push.notify_note(order, :card_only)

      assert_received {:queue_rejected, "notifications"}

      assert {:error, {:push_not_enqueued, %Ecto.Changeset{}}} =
               Push.notify_items_removed(order, ["Сыр"])

      assert_received {:queue_rejected, "notifications"}
    end)

    assert notification_jobs(NoteWorker, %{"order_id" => order.id}) == []
  end

  defp assert_recoverable(event, worker, args) do
    job = %Oban.Job{args: %{"event_id" => event.id, "subscriber" => "push"}}

    rejecting_insert(fn ->
      assert {:error, {:push_not_enqueued, %Ecto.Changeset{}}} = DeliverWorker.perform(job)
      assert_received {:queue_rejected, "notifications"}
    end)

    assert Repo.get_by!(Delivery, event_id: event.id, subscriber: "push").status == "pending"
    assert notification_jobs(worker, args) == []

    assert :ok = DeliverWorker.perform(job)
    assert Repo.get_by!(Delivery, event_id: event.id, subscriber: "push").status == "delivered"
    assert [notification] = notification_jobs(worker, args)

    # Even after the notification leaves the worker's uniqueness window, the
    # delivered outbox record must prevent a repeated event from enqueueing it.
    notification
    |> Ecto.Changeset.change(state: "completed", completed_at: DateTime.utc_now())
    |> Repo.update!()

    assert :ok = DeliverWorker.perform(job)
    assert :ok = DeliverWorker.perform(job)
    assert [%{id: id}] = notification_jobs(worker, args)
    assert id == notification.id
  end

  defp notification_jobs(worker, args) do
    Repo.all(
      from(j in Oban.Job,
        where: j.worker == ^Oban.Worker.to_string(worker),
        where: fragment("? @> ?::jsonb", j.args, ^args)
      )
    )
  end

  defp rejecting_insert(fun) do
    config = Oban.config()
    :ok = Supervisor.terminate_child(Delivest.Supervisor, Oban)

    try do
      {:ok, _pid} = Registry.register(Oban.Registry, Oban, %{config | engine: __MODULE__})
      fun.()
    after
      Registry.unregister(Oban.Registry, Oban)
      {:ok, _pid} = Supervisor.restart_child(Delivest.Supervisor, Oban)
    end
  end
end
