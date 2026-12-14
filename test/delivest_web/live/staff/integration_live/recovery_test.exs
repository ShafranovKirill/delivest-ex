defmodule DelivestWeb.Staff.IntegrationLive.RecoveryTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures
  require Ecto.Query

  alias Delivest.Events.{Delivery, Event}
  alias Delivest.Identity.RolePresets
  alias Delivest.Integrations.Crm.{Command, CommandWorker}
  alias Delivest.Oms.Order
  alias Delivest.Oms.Order.CrmSync
  alias Delivest.Repo

  defp branch do
    suffix = System.unique_integer([:positive])
    insert(:branch, name: "Recovery #{suffix}", slug: "recovery-#{suffix}", code: "R#{suffix}")
  end

  defp sign_in(conn, branch, permissions) do
    staff_session(conn, register_staff(branch, permissions), branch)
  end

  defp register_staff(branch, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: staff, branch: branch)
    staff
  end

  defp staff_session(conn, staff, branch) do
    init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
  end

  defp next_sequence(order) do
    %{rows: [[sequence]]} =
      Repo.query!(
        """
        INSERT INTO event_sequences (aggregate_type, aggregate_id, value)
        VALUES ('order', $1, 1)
        ON CONFLICT (aggregate_type, aggregate_id)
        DO UPDATE SET value = event_sequences.value + 1
        RETURNING value
        """,
        [Ecto.UUID.dump!(order.id)]
      )

    sequence
  end

  test "authorized branch operator sees bounded manual recovery and confirmation controls", %{
    conn: conn
  } do
    branch = branch()
    order = order_fixture(branch.id)

    event =
      Repo.insert!(%Event{
        type: "order.status_changed",
        aggregate_type: "order",
        aggregate_id: order.id,
        sequence: next_sequence(order),
        branch_id: branch.id
      })

    delivery = Repo.insert!(%Delivery{event_id: event.id, subscriber: "crm", status: "blocked"})

    command =
      Repo.insert!(%Command{
        order_id: order.id,
        provider: "frontpad",
        action: "update",
        args: %{"changes" => %{"comment" => "changed"}},
        job_id: System.unique_integer([:positive]),
        status: "unknown"
      })

    conn = sign_in(conn, branch, ["admin", "integrations.read", "orders.update"])

    {:ok, index, _} = live(conn, ~p"/staff/b/#{branch}/integrations")
    assert has_element?(index, "#integration-recovery")

    {:ok, recovery, _} = live(conn, ~p"/staff/b/#{branch}/integrations/recovery")
    assert has_element?(recovery, "#recovery-events")
    assert has_element?(recovery, "#recovery-commands")
    refute has_element?(recovery, "#recovery-confirm")
    assert has_element?(recovery, "#event-done-event-#{event.id}-crm")
    assert has_element?(recovery, "#command-done-command-#{command.id}")

    recovery |> element("#event-done-event-#{event.id}-crm") |> render_click()
    assert has_element?(recovery, "#recovery-confirm")

    assert Repo.get_by!(Delivery, event_id: delivery.event_id, subscriber: delivery.subscriber).status ==
             "blocked"

    recovery |> element("#recovery-confirm-button") |> render_click()

    assert Repo.get_by!(Delivery, event_id: delivery.event_id, subscriber: delivery.subscriber).status ==
             "resolved"

    recovery |> element("#command-done-command-#{command.id}") |> render_click()
    recovery |> element("#recovery-confirm-button") |> render_click()
    assert Repo.reload!(command).status == "resolved"
    recovery |> element("#recovery-refresh") |> render_click()
  end

  test "manager and operator can inspect CRM commands and resolve only event deliveries", %{
    conn: conn
  } do
    branch = branch()
    order = order_fixture(branch.id)
    time = DateTime.utc_now()
    command = command(order, time)

    for {name, sequence} <- [{"Менеджер филиала", 2_000}, {"Оператор", 2_001}] do
      {delivery_id, subscriber} = blocked_delivery(order, sequence, "crm", time)
      conn = sign_in(conn, branch, preset(name))
      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/integrations/recovery")

      assert has_element?(view, "#command-#{command.id}")
      assert has_element?(view, "#command-#{command.id} [data-role='command-escalation']")
      view |> element("#event-done-event-#{delivery_id}-#{subscriber}") |> render_click()
      view |> element("#recovery-confirm-button") |> render_click()

      assert Repo.get_by!(Delivery, event_id: delivery_id, subscriber: subscriber).status ==
               "resolved"

      for action <- ["done", "retry"] do
        refute has_element?(view, "#command-#{action}-command-#{command.id}")

        render_click(view, "choose", %{
          "kind" => "command",
          "id" => to_string(command.id),
          "action" => action
        })

        refute has_element?(view, "#recovery-confirm")
      end
    end

    assert Repo.reload!(command).status == "unknown"
    refute command_job?(command)
  end

  test "revoking admin in an open confirmation removes command actions and prevents changes", %{
    conn: conn
  } do
    branch = branch()
    order = order_fixture(branch.id)
    command = command(order, DateTime.utc_now())

    for action <- ["done", "retry"] do
      staff = register_staff(branch, preset("Администратор"))
      session = staff_session(conn, staff, branch)
      {:ok, view, _} = live(session, ~p"/staff/b/#{branch}/integrations/recovery")

      view |> element("#command-#{action}-command-#{command.id}") |> render_click()
      assert has_element?(view, "#recovery-confirm")

      staff.role
      |> Ecto.Changeset.change(permissions: preset("Менеджер филиала"))
      |> Repo.update!()

      view |> element("#recovery-confirm-button") |> render_click()

      assert has_element?(view, "#flash-error")
      refute has_element?(view, "#recovery-confirm")
      refute has_element?(view, "#command-done-command-#{command.id}")
      refute has_element?(view, "#command-retry-command-#{command.id}")
      assert Repo.reload!(command).status == "unknown"
      refute command_job?(command)
    end
  end

  test "permission change broadcasts close an open CRM confirmation", %{conn: conn} do
    branch = branch()
    order = order_fixture(branch.id)
    command = command(order, DateTime.utc_now())

    for event <- [:role_updated, :staff_updated] do
      staff = register_staff(branch, preset("Администратор"))
      session = staff_session(conn, staff, branch)
      {:ok, view, _} = live(session, ~p"/staff/b/#{branch}/integrations/recovery")

      view |> element("#command-retry-command-#{command.id}") |> render_click()
      assert has_element?(view, "#recovery-confirm")

      staff.role
      |> Ecto.Changeset.change(permissions: preset("Менеджер филиала"))
      |> Repo.update!()

      Cachex.del(:staff_cache, staff.id)

      topic =
        case event do
          :role_updated -> "role_updates:#{staff.role_id}"
          :staff_updated -> "staff_updates:#{staff.id}"
        end

      Phoenix.PubSub.broadcast(Delivest.PubSub, topic, event)
      _ = :sys.get_state(view.pid)

      assert has_element?(view, "#flash-error")
      refute has_element?(view, "#recovery-confirm")
      refute has_element?(view, "#command-retry-command-#{command.id}")
      assert Repo.reload!(command).status == "unknown"
      refute command_job?(command)
    end
  end

  test "three independent pages cover 150 tied records within the branch after status changes", %{
    conn: conn
  } do
    branch = branch()
    foreign_branch = branch()
    order = order_fixture(branch.id)
    foreign = order_fixture(foreign_branch.id)
    time = DateTime.utc_now(:second)
    event_time = DateTime.utc_now()

    event_ids =
      for index <- 1..149 do
        {id, subscriber} = blocked_delivery(order, index + 2_000, "crm", event_time)

        if index == 100 do
          Repo.insert!(%Delivery{event_id: id, subscriber: "loyalty", status: "blocked"})
          [{id, subscriber}, {id, "loyalty"}]
        else
          [{id, subscriber}]
        end
      end
      |> List.flatten()

    commands = for _ <- 1..150, do: command(order, event_time)
    syncs = for index <- 1..150, do: unknown_order(order, index + 2_000, time)

    {foreign_event, subscriber} = blocked_delivery(foreign, 2_000, "crm", event_time)
    foreign_command = command(foreign, event_time)
    foreign_sync = unknown_order(foreign, 2_000, time)

    conn = sign_in(conn, branch, preset("Менеджер филиала"))
    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/integrations/recovery")

    expected = %{
      "events" => Enum.map(event_ids, fn {id, subscriber} -> "event-#{id}-#{subscriber}" end),
      "commands" => Enum.map(commands, &"command-#{&1.id}"),
      "syncs" => syncs |> Enum.map(&"sync-#{&1.id}") |> Enum.sort()
    }

    first_pages =
      Map.new(expected, fn {section, ids} ->
        page = row_ids(view, section)
        assert page == Enum.take(ids, 100)
        assert has_element?(view, "#recovery-#{section}-next")
        refute has_element?(view, "#recovery-#{section}-previous")
        {section, page}
      end)

    # Removing rows or moving a visible sync to the end cannot shift or duplicate page two.
    {event_id, event_subscriber} = hd(event_ids)

    Repo.get_by!(Delivery, event_id: event_id, subscriber: event_subscriber)
    |> Ecto.Changeset.change(status: "resolved")
    |> Repo.update!()

    hd(commands) |> Ecto.Changeset.change(status: "resolved") |> Repo.update!()
    moved_sync = Enum.min_by(syncs, & &1.id)

    moved_sync
    |> Order.crm_changeset(%{status: "failed"})
    |> Ecto.Changeset.change(updated_at: DateTime.add(time, 1, :second))
    |> Repo.update!()

    for section <- ["events", "commands", "syncs"] do
      view |> element("#recovery-#{section}-next") |> render_click()
      second_page = row_ids(view, section)
      assert second_page == Enum.drop(expected[section], 100)
      assert MapSet.disjoint?(MapSet.new(second_page), MapSet.new(first_pages[section]))
      refute has_element?(view, "#recovery-#{section}-next")
      assert has_element?(view, "#recovery-#{section}-previous")

      case section do
        "events" ->
          assert row_ids(view, "commands") == first_pages["commands"]
          assert row_ids(view, "syncs") == first_pages["syncs"]

        "commands" ->
          assert row_ids(view, "events") == Enum.drop(expected["events"], 100)
          assert row_ids(view, "syncs") == first_pages["syncs"]

        "syncs" ->
          assert row_ids(view, "events") == Enum.drop(expected["events"], 100)
          assert row_ids(view, "commands") == Enum.drop(expected["commands"], 100)
      end
    end

    for section <- ["events", "commands", "syncs"] do
      view |> element("#recovery-#{section}-previous") |> render_click()
      assert row_ids(view, section) == expected[section] |> tl() |> Enum.take(100)
    end

    refute has_element?(view, "#event-#{foreign_event}-#{subscriber}")
    refute has_element?(view, "#command-#{foreign_command.id}")
    refute has_element?(view, "#sync-#{foreign_sync.id}")
  end

  defp preset(name) do
    Enum.find_value(RolePresets.all(), fn role -> if role.name == name, do: role.permissions end)
  end

  defp command(order, timestamp) do
    Repo.insert!(%Command{
      order_id: order.id,
      provider: "frontpad",
      action: "update",
      status: "unknown",
      inserted_at: timestamp,
      updated_at: timestamp
    })
  end

  defp command_job?(command) do
    Repo.exists?(
      Ecto.Query.from(job in Oban.Job,
        where: job.worker == ^Oban.Worker.to_string(CommandWorker),
        where: fragment("?->>'command_id' = ?", job.args, ^to_string(command.id))
      )
    )
  end

  defp blocked_delivery(order, sequence, subscriber, timestamp) do
    event =
      Repo.insert!(%Event{
        type: "order.status_changed",
        aggregate_type: "order",
        aggregate_id: order.id,
        sequence: sequence,
        branch_id: order.branch_id,
        inserted_at: timestamp
      })

    Repo.insert!(%Delivery{event_id: event.id, subscriber: subscriber, status: "blocked"})
    {event.id, subscriber}
  end

  defp unknown_order(reference, number, timestamp) do
    Repo.insert!(%Order{
      branch_id: reference.branch_id,
      cart_id: reference.cart_id,
      number: "#{reference.number}-#{number}",
      daily_number: number,
      business_date: reference.business_date,
      inserted_at: timestamp,
      updated_at: timestamp,
      crm: %CrmSync{provider: "frontpad", status: "unknown", alert: "Verify CRM"}
    })
  end

  defp row_ids(view, section) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("tbody#recovery-#{section} tr[id]")
    |> LazyHTML.attribute("id")
  end

  test "read-only staff cannot enter manual recovery", %{conn: conn} do
    branch = branch()
    conn = sign_in(conn, branch, ["integrations.read"])

    {:ok, index, _} = live(conn, ~p"/staff/b/#{branch}/integrations")
    refute has_element?(index, "#integration-recovery")
    assert {:error, {:redirect, _}} = live(conn, ~p"/staff/b/#{branch}/integrations/recovery")
  end

  test "staff cannot enter another branch's recovery", %{conn: conn} do
    branch = branch()
    other = branch()
    conn = sign_in(conn, branch, ["integrations.read", "orders.update"])

    assert {:error, {:redirect, _}} = live(conn, ~p"/staff/b/#{other}/integrations/recovery")
  end

  test "a stale CRM send appears only in its branch and opens existing order resolution", %{
    conn: conn
  } do
    branch = branch()
    other = branch()
    stale = DateTime.add(DateTime.utc_now(:second), -700, :second)

    own =
      branch.id
      |> order_fixture()
      |> Ecto.Changeset.change(
        crm: %CrmSync{provider: "frontpad", status: "sending", sending_started_at: stale}
      )
      |> Repo.update!()

    foreign =
      other.id
      |> order_fixture()
      |> Ecto.Changeset.change(
        crm: %CrmSync{provider: "frontpad", status: "sending", sending_started_at: stale}
      )
      |> Repo.update!()

    conn = sign_in(conn, branch, ["orders.update"])
    {:ok, recovery, _} = live(conn, ~p"/staff/b/#{branch}/integrations/recovery")

    assert has_element?(recovery, "#recovery-syncs")

    assert has_element?(
             recovery,
             "#sync-open-#{own.id}[href='/staff/b/#{branch.slug}/orders/#{own.id}']"
           )

    refute has_element?(recovery, "#sync-open-#{foreign.id}")
    assert Repo.reload!(own).crm.status == "unknown"
    assert Repo.reload!(foreign).crm.status == "sending"
  end
end
