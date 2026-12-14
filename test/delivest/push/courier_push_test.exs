defmodule Delivest.Push.CourierPushTest do
  use Delivest.DataCase, async: true
  use Oban.Testing, repo: Delivest.Repo

  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.{Couriers, Features, Oms, Push, PushClient}
  alias Delivest.Couriers.Delivery
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Oms.Orders
  alias Delivest.Push.{Subscription, Worker}
  alias DelivestWeb.Client.Order.OrderJSON

  setup do
    branch = insert(:branch)
    Repo.insert!(%BranchInfo{branch_id: branch.id, couriers: %{}})
    {:ok, _} = Features.configure("couriers", :franchise, true, actor: "test")
    {:ok, _} = Features.configure("couriers", {:branch, branch.id}, true, actor: "test")

    operator =
      insert(:staff, role: build(:role, permissions: ["orders.update"]), branches: [branch])
      |> Repo.preload([:role, :branches])

    courier =
      insert(:staff,
        name: "Иван",
        phone: "+79001112233",
        role: build(:role, permissions: ["orders.deliver"]),
        branches: [branch]
      )
      |> Repo.preload([:role, :branches])

    order =
      branch.id
      |> order_fixture()
      |> Ecto.Changeset.change(
        fulfillment_type: :delivery,
        session_id: "courier-push",
        guest_session_access: true
      )
      |> Repo.update!()

    client = PushClient.new()
    {:ok, _subscription} = Push.subscribe(order, PushClient.subscription_attrs(client))

    test_pid = self()

    Req.Test.stub(Delivest.Push.Sender, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:push, body})
      Plug.Conn.send_resp(conn, 201, "")
    end)

    %{branch: branch, operator: operator, courier: courier, order: order, client: client}
  end

  defp advance(order, statuses, operator) do
    Enum.reduce(statuses, order, fn to, order ->
      {:ok, order} = Orders.advance_order(order, to, {:staff, operator})
      deliver_events()
      order
    end)
  end

  defp pushed(ctx) do
    :ok = perform_job(Worker, %{"order_id" => ctx.order.id})
    collect(ctx.client, [])
  end

  defp collect(client, bodies) do
    receive do
      {:push, body} -> collect(client, [PushClient.decrypt(client, body)["body"] | bodies])
    after
      0 -> Enum.reverse(bodies)
    end
  end

  test "the customer learns who is coming and who brings the order", ctx do
    order = advance(ctx.order, [:accepted, :preparing], ctx.operator)
    pushed(ctx)

    Orders.subscribe_owner(:session, order.session_id)
    delivery = Couriers.active(order.id)
    {:ok, _delivery} = Couriers.take(ctx.courier, ctx.branch.id, delivery.id)

    assert_receive {:client_order, published}

    assert %{courier: %{provider: :staff, name: "Иван", phone: "+79001112233", tracking_url: nil}} =
             OrderJSON.active_order_data(published)

    assert pushed(ctx) == ["Courier Иван is heading to pick up order #{order.daily_number}"]
    assert pushed(ctx) == []

    order = advance(Repo.reload!(order), [:ready], ctx.operator)
    pushed(ctx)

    {:ok, _order} = Couriers.pick_up(ctx.courier, ctx.branch.id, delivery.id)
    deliver_events()
    assert pushed(ctx) == ["Courier Иван is on the way with order #{order.daily_number}"]
  end

  test "disabled courier providers are absent from active order JSON", ctx do
    own_delivery = %Delivery{provider: :staff, status: :assigned, courier: ctx.courier}
    own_order = %{ctx.order | deliveries: [own_delivery]}
    assert %{courier: %{provider: :staff}} = OrderJSON.active_order_data(own_order)

    {:ok, _} = Features.configure("couriers", {:branch, ctx.branch.id}, false, actor: "test")
    assert %{courier: nil} = OrderJSON.active_order_data(own_order)

    yandex_delivery = %Delivery{
      provider: :yandex,
      status: :assigned,
      details: %{
        "performer" => %{"name" => "Яндекс"},
        "tracking_url" => "https://example.test/track"
      }
    }

    yandex_order = %{ctx.order | deliveries: [yandex_delivery]}
    assert %{courier: %{provider: :yandex}} = OrderJSON.active_order_data(yandex_order)

    {:ok, _} =
      Features.configure("integration_yandex_delivery", :franchise, false, actor: "test")

    assert %{courier: nil} = OrderJSON.active_order_data(yandex_order)
  end

  test "no courier is shown before one takes the order", ctx do
    order = advance(ctx.order, [:accepted, :preparing], ctx.operator)
    [order] = Oms.Orders.list_active_orders(order.session_id)

    assert %{courier: nil} = OrderJSON.active_order_data(order)
    assert pushed(ctx) == ["Order #{order.daily_number} is being prepared"]
  end

  test "the retry only sends the courier message if status was already accepted", ctx do
    order = advance(ctx.order, [:accepted, :preparing], ctx.operator)
    delivery = Couriers.active(order.id)
    {:ok, _delivery} = Couriers.take(ctx.courier, ctx.branch.id, delivery.id)
    test_pid = self()
    statuses = :atomics.new(1, [])

    Req.Test.stub(Delivest.Push.Sender, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      status = if :atomics.add_get(statuses, 1, 1) == 2, do: 503, else: 201
      send(test_pid, {:push, body})
      Plug.Conn.send_resp(conn, status, "")
    end)

    assert {:error, :push_failed} = perform_job(Worker, %{"order_id" => order.id})
    courier = "Courier Иван is heading to pick up order #{order.daily_number}"
    assert_receive {:push, status_body}
    assert_receive {:push, failed_body}
    status = PushClient.decrypt(ctx.client, status_body)
    failed = PushClient.decrypt(ctx.client, failed_body)
    assert status["body"] == "Order #{order.daily_number} is being prepared"
    assert failed["body"] == courier
    assert status["id"] != failed["id"]

    assert :ok = perform_job(Worker, %{"order_id" => order.id})
    assert_receive {:push, retry_body}
    assert PushClient.decrypt(ctx.client, retry_body) == failed
    refute_received {:push, _other}
    assert pushed(ctx) == []
  end

  test "an active lease defers a competing job and an expired lease can be replaced", ctx do
    order = advance(ctx.order, [:accepted, :preparing], ctx.operator)
    test_pid = self()
    subscription = Repo.get_by!(Subscription, order_id: order.id)
    former_token = Ecto.UUID.generate()

    subscription
    |> Ecto.Changeset.change(
      push_lease_token: former_token,
      push_lease_until: DateTime.add(DateTime.utc_now(), -1, :second)
    )
    |> Repo.update!()

    Req.Test.stub(Delivest.Push.Sender, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert Repo.reload!(subscription).push_lease_token != former_token
      assert {:snooze, _} = perform_job(Worker, %{"order_id" => order.id})

      case PushClient.decrypt(ctx.client, body)["body"] do
        "Order " <> _ = text ->
          if String.ends_with?(text, "is being prepared") do
            order |> Repo.reload!() |> Ecto.Changeset.change(status: :ready) |> Repo.update!()
          end
      end

      send(test_pid, {:push, body})
      Plug.Conn.send_resp(conn, 201, "")
    end)

    assert pushed(ctx) == ["Order #{order.daily_number} is being prepared"]
    assert Repo.reload!(subscription).push_lease_token == nil
    assert pushed(ctx) == ["Order #{order.daily_number} is ready and will be on its way soon"]
    assert pushed(ctx) == []
  end

  test "the client is told the Yandex courier takes only a card", ctx do
    assert :ok = Push.notify_note(ctx.order, :card_only)
    assert %{success: 1} = Oban.drain_queue(queue: :notifications)

    assert_receive {:push, body}
    assert PushClient.decrypt(ctx.client, body)["body"] =~ "only a card"
  end
end
