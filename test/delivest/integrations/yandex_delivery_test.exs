defmodule Delivest.Integrations.YandexDeliveryTest do
  use Delivest.DataCase, async: true
  use Oban.Testing, repo: Delivest.Repo

  import Delivest.Factory
  import Delivest.OrderFixtures
  import ExUnit.CaptureLog

  alias Delivest.Couriers
  alias Delivest.Couriers.Delivery
  alias Delivest.DeliveryMeasurement.ActualEvent
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.YandexDelivery
  alias Delivest.Features.Gate
  alias Delivest.Integrations.Poller.Worker, as: PollWorker

  alias Delivest.Integrations.YandexDelivery.{
    ClaimLookupWorker,
    ClaimRequestWorker,
    Journal,
    Settings
  }

  alias Delivest.Oms.{Order, Orders, OrderTransition}
  alias Delivest.Push.NoteWorker

  @settings %Settings{token: "y-token", contact_email: "kitchen@example.com"}

  test "a claim sync log records its ID and HTTP status without the provider message" do
    delivery = %Delivery{id: Ecto.UUID.generate(), external_id: "claim-privacy"}

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"code" => "diagnostic-street-marker 79990002185"})
    end)

    log =
      capture_log(fn ->
        assert {:error, {:yandex_delivery, 400, _original_code}} =
                 YandexDelivery.sync(delivery, @settings)
      end)

    assert log =~ delivery.id
    assert log =~ "400"
    refute log =~ "diagnostic-street-marker"
    refute log =~ "79990002185"
  end

  setup do
    {:ok, yandex} = Agent.start_link(fn -> %{claims: %{}, created: 0} end)
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      conn = Plug.Conn.fetch_query_params(conn)
      body = if body == "", do: %{}, else: Jason.decode!(body)
      path = String.replace_prefix(conn.request_path, "/b2b/cargo/integration/v2", "")
      send(test_pid, {:yandex, path, conn.query_params, body})
      respond(conn, yandex, path, conn.query_params, body)
    end)

    %{yandex: yandex}
  end

  defp respond(conn, yandex, "/claims/create", %{"request_id" => request_id}, _body) do
    claim_id = "claim-" <> request_id

    case Agent.get_and_update(yandex, fn state ->
           {state[:failures], Map.put(state, :failures, tl_or_empty(state[:failures]))}
         end) do
      [:timeout | _] -> Req.Test.transport_error(conn, :timeout)
      [:lost | _] -> create_claim(yandex, claim_id, :lost, conn)
      [:error | _] -> Plug.Conn.send_resp(conn, 500, "")
      [:rejected | _] -> Plug.Conn.send_resp(conn, 400, "")
      _none -> create_claim(yandex, claim_id, :ok, conn)
    end
  end

  defp respond(conn, yandex, "/claims/search", _query, %{"external_order_id" => number}) do
    case Agent.get(yandex, & &1[:lookup_response]) do
      :timeout ->
        Req.Test.transport_error(conn, :timeout)

      nil ->
        claims = yandex |> Agent.get(& &1.claims) |> Map.values()
        Req.Test.json(conn, %{"claims" => if(number, do: claims, else: [])})

      response ->
        Req.Test.json(conn, response)
    end
  end

  defp respond(conn, yandex, "/claims/info", %{"claim_id" => claim_id}, _body),
    do: Req.Test.json(conn, Agent.get(yandex, &get_in(&1, [:claims, claim_id])))

  defp respond(conn, yandex, "/claims/journal", _query, _body) do
    events =
      yandex
      |> Agent.get(& &1.claims)
      |> Enum.map(fn {id, claim} -> %{"claim_id" => id, "new_status" => claim["status"]} end)

    Req.Test.json(conn, %{"cursor" => "cursor-#{length(events)}", "events" => events})
  end

  defp respond(conn, _yandex, "/offers/calculate", _query, _body) do
    Req.Test.json(conn, %{
      "offers" => [
        %{
          "price" => %{"total_price" => "673.0"},
          "pickup_interval" => %{
            "from" => "2026-07-17T08:02:26+00:00",
            "to" => "2026-07-17T08:42:26+00:00"
          },
          "delivery_interval" => %{
            "from" => "2026-07-17T08:02:26+00:00",
            "to" => "2026-07-17T09:15:43+00:00"
          }
        },
        %{"price" => %{"total_price" => "810.5"}}
      ]
    })
  end

  defp respond(conn, _yandex, "/claims/set-point-ready", _query, _body),
    do: Req.Test.json(conn, %{"id" => "ok"})

  defp respond(conn, yandex, "/claims/cancel-info", _query, _body) do
    case Agent.get(yandex, & &1[:cancel_state]) do
      :timeout ->
        Req.Test.transport_error(conn, :timeout)

      :inappropriate ->
        conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{"code" => "inappropriate_status"})

      "paid" ->
        Req.Test.json(conn, %{"cancel_state" => "paid", "price" => "150.00"})

      _free ->
        Req.Test.json(conn, %{"cancel_state" => "free"})
    end
  end

  defp respond(conn, yandex, "/claims/cancel", %{"claim_id" => claim_id}, _body) do
    case Agent.get(yandex, & &1[:cancel_response]) do
      :timeout ->
        Req.Test.transport_error(conn, :timeout)

      :inappropriate ->
        conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{"code" => "inappropriate_status"})

      _response ->
        set_status(yandex, claim_id, "cancelled")
        Req.Test.json(conn, %{"id" => claim_id, "status" => "cancelled"})
    end
  end

  defp respond(conn, yandex, "/claims/accept", %{"claim_id" => claim_id}, _body) do
    set_status(yandex, claim_id, "accepted")
    Req.Test.json(conn, %{"id" => claim_id, "status" => "accepted"})
  end

  defp respond(%{method: "GET"} = conn, _yandex, "/claims/tracking-links", _query, _body) do
    Req.Test.json(conn, %{
      "route_points" => [
        %{"id" => 11, "type" => "source", "visit_order" => 1, "sharing_link" => "https://a"},
        %{"id" => 12, "type" => "destination", "visit_order" => 2, "sharing_link" => "https://b"}
      ]
    })
  end

  defp respond(conn, _yandex, "/claims/points-eta", _query, _body) do
    Req.Test.json(conn, %{
      "route_points" => [
        %{
          "visit_order" => 1,
          "visit_status" => "visited",
          "visited_at" => %{"expected" => "2026-07-17T08:00:00Z"}
        },
        %{
          "visit_order" => 2,
          "visit_status" => "pending",
          "visited_at" => %{"expected" => "2026-07-17T08:40:00Z"}
        }
      ]
    })
  end

  defp respond(conn, _yandex, "/driver-voiceforwarding", _query, _body),
    do: Req.Test.json(conn, %{"phone" => "+79000000001", "ext" => "0163"})

  defp tl_or_empty([_ | rest]), do: rest
  defp tl_or_empty(_none), do: []

  defp create_claim(yandex, claim_id, mode, conn) do
    Agent.update(yandex, fn state ->
      state
      |> put_in([:claims, claim_id], claim(claim_id, "new"))
      |> Map.update!(:created, &(&1 + 1))
    end)

    if mode == :lost,
      do: Req.Test.transport_error(conn, :timeout),
      else: Req.Test.json(conn, %{"id" => claim_id, "status" => "new", "version" => 1})
  end

  defp claim(claim_id, status) do
    %{
      "id" => claim_id,
      "status" => status,
      "version" => 3,
      "pricing" => %{"offer" => %{"price" => "250.00"}},
      "route_points" => [
        %{"id" => 11, "type" => "source"},
        %{"id" => 12, "type" => "destination"}
      ]
    }
  end

  defp set_status(yandex, claim_id, status, extra \\ %{}) do
    Agent.update(yandex, fn state ->
      update_in(
        state,
        [:claims, claim_id],
        &(&1 |> Map.put("status", status) |> Map.merge(extra))
      )
    end)
  end

  defp branch(settings \\ @settings, couriers \\ %{source: :yandex, search: :preparing}) do
    branch = insert(:branch, name: "Центральный")

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      city: "Тюмень",
      address: "ул Ленина, 1",
      latitude: 57.15,
      longitude: 65.53,
      phone_number: "+73452000000",
      couriers: couriers,
      yandex_delivery: settings
    })

    branch
  end

  defp operator(branch) do
    insert(:staff, role: build(:role, permissions: ["orders.update"]), branches: [branch])
    |> Repo.preload([:role, :branches])
  end

  defp order(branch, changes \\ []) do
    client = insert(:client, phone: "+79001112233", name: "Анна")

    branch.id
    |> order_fixture(price: 30_000, quantity: 2)
    |> Ecto.Changeset.change(
      Keyword.merge(
        [
          fulfillment_type: :delivery,
          client_id: client.id,
          customer_phone: client.phone,
          customer_name: client.name,
          total_amount: 60_000,
          address: %Order.Address{
            city: "Тюмень",
            street: "ул Республики",
            house: "10",
            entrance: "2",
            floor: "5",
            apartment: "48",
            intercom: "48К",
            latitude: 57.1,
            longitude: 65.5
          }
        ],
        changes
      )
    )
    |> Repo.update!()
  end

  defp cooking(order, operator) do
    Enum.reduce([:accepted, :preparing], order, fn to, order ->
      {:ok, order} = Orders.advance_order(order, to, {:staff, operator})
      deliver_events()
      order
    end)
  end

  defp poll(branch) do
    result = perform_job(PollWorker, %{poller: "yandex_delivery", target: branch.id})
    deliver_events()
    result
  end

  describe "a lost answer to claim creation" do
    setup do
      Application.put_env(:delivest, :yandex_delivery_retry_pause, 0)
      on_exit(fn -> Application.delete_env(:delivest, :yandex_delivery_retry_pause) end)
    end

    defp fail_creation(yandex, failures),
      do: Agent.update(yandex, &Map.put(&1, :failures, failures))

    test "a timeout is retried with the same request id", %{yandex: yandex} do
      fail_creation(yandex, [:timeout])
      branch = branch()
      order = order(branch) |> cooking(operator(branch))

      delivery = Couriers.active(order.id)
      assert delivery.external_id == "claim-" <> delivery.id
      assert Agent.get(yandex, & &1.created) == 1
      assert_received {:yandex, "/claims/create", %{"request_id" => id}, _body}
      assert_received {:yandex, "/claims/create", %{"request_id" => ^id}, _body}
    end

    test "recovering an active cash claim switches it to card and enqueues one note", %{
      yandex: yandex
    } do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      order = order(branch, payment_method: :cash) |> cooking(operator(branch))
      delivery = Couriers.active(order.id)
      args = lookup_args(delivery, order)
      assert Repo.reload!(order).payment_method == :cash

      assert :ok = perform_job(ClaimLookupWorker, args)
      assert :ok = perform_job(ClaimLookupWorker, args)
      assert Repo.reload!(order).payment_method == :card_offline

      assert [_] =
               all_enqueued(worker: NoteWorker, args: %{order_id: order.id, note: "card_only"})
    end

    test "when retries get no answer the claim is looked up by the order number", %{
      yandex: yandex
    } do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      order = order(branch) |> cooking(operator(branch))

      delivery = Couriers.active(order.id)
      assert delivery.status == :searching
      assert delivery.external_id == nil

      assert :ok = perform_job(ClaimLookupWorker, lookup_args(delivery, order))
      assert Repo.reload!(delivery).external_id == "claim-" <> delivery.id
      assert Agent.get(yandex, & &1.created) == 1
    end

    test "lookup continues after manual pickup of an ambiguous claim", %{yandex: yandex} do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      operator = operator(branch)
      order = order(branch) |> cooking(operator)
      delivery = Couriers.active(order.id)
      assert delivery.external_id == nil

      {:ok, ready} = Orders.advance_order(order, :ready, {:staff, operator})

      assert {:ok, %Order{status: :delivering}} =
               Orders.advance_order(ready, :delivering, {:staff, operator},
                 delivery_id: delivery.id,
                 reason: "Курьер забрал заказ"
               )

      assert :ok = perform_job(ClaimLookupWorker, lookup_args(delivery, order))
      assert Repo.reload!(delivery).external_id == "claim-" <> delivery.id
    end

    test "no claim within the window closes the attempt", %{yandex: yandex} do
      fail_creation(yandex, [:timeout, :timeout, :timeout])
      branch = branch()
      order = order(branch) |> cooking(operator(branch))
      delivery = Couriers.active(order.id)

      args = %{lookup_args(delivery, order) | "started_at" => System.os_time(:second) - 301}
      assert :ok = perform_job(ClaimLookupWorker, args)
      assert %Delivery{status: :failed, close_reason: :provider_error} = Repo.reload!(delivery)
    end

    test "no claim yet schedules another lookup", %{yandex: yandex} do
      fail_creation(yandex, [:timeout, :timeout, :timeout])
      branch = branch()
      order = order(branch) |> cooking(operator(branch))
      delivery = Couriers.active(order.id)

      assert {:snooze, _} = perform_job(ClaimLookupWorker, lookup_args(delivery, order))
      assert Repo.reload!(delivery).status == :searching
      assert_enqueued(worker: ClaimLookupWorker, args: %{delivery_id: delivery.id})
    end

    test "a lookup timeout at the deadline keeps the same request available for reconciliation",
         %{
           yandex: yandex
         } do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      Agent.update(yandex, &Map.put(&1, :lookup_response, :timeout))
      branch = branch()
      operator = operator(branch)
      order = order(branch) |> cooking(operator)
      delivery = Couriers.active(order.id)
      args = %{lookup_args(delivery, order) | "started_at" => System.os_time(:second) - 301}

      assert {:snooze, _} = perform_job(ClaimLookupWorker, args)
      assert {:error, :already_searching} = Couriers.find(operator, order)
      assert Repo.reload!(delivery).details["lookup_review"] == true
      assert Agent.get(yandex, & &1.created) == 1

      Agent.update(yandex, &Map.delete(&1, :lookup_response))
      assert :ok = perform_job(ClaimLookupWorker, args)
      assert %Delivery{external_id: "claim-" <> _, details: details} = Repo.reload!(delivery)
      refute details["lookup_review"]
      assert Agent.get(yandex, & &1.created) == 1
    end

    test "multiple claims for the order number require reconciliation", %{yandex: yandex} do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      operator = operator(branch)
      order = order(branch) |> cooking(operator)
      delivery = Couriers.active(order.id)
      args = %{lookup_args(delivery, order) | "started_at" => System.os_time(:second) - 301}

      Agent.update(
        yandex,
        &Map.put(&1, :lookup_response, %{
          "claims" => [%{"id" => "claim-one"}, %{"id" => "claim-two"}]
        })
      )

      assert {:snooze, _} = perform_job(ClaimLookupWorker, args)
      assert %Delivery{external_id: nil, status: :searching} = Repo.reload!(delivery)
      assert {:error, :already_searching} = Couriers.find(operator, order)
      assert Agent.get(yandex, & &1.created) == 1
    end

    test "a rejection of the retry keeps a lost first create under reconciliation", %{
      yandex: yandex
    } do
      fail_creation(yandex, [:lost, :rejected])
      branch = branch()
      operator = operator(branch)
      order = order(branch) |> cooking(operator)

      delivery = Couriers.active(order.id)
      assert %Delivery{external_id: nil, status: :searching} = delivery
      assert {:error, :already_searching} = Couriers.find(operator, order)
      assert :ok = perform_job(ClaimLookupWorker, lookup_args(delivery, order))
      assert Repo.reload!(delivery).external_id == "claim-" <> delivery.id
      assert_received {:yandex, "/claims/create", %{"request_id" => id}, _body}
      assert_received {:yandex, "/claims/create", %{"request_id" => ^id}, _body}
      refute_received {:yandex, "/claims/create", _query, _body}
      assert Agent.get(yandex, & &1.created) == 1
    end

    test "a local cancellation and late response cannot start a second request", %{yandex: yandex} do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      operator = operator(branch)
      order = order(branch, payment_method: :cash) |> cooking(operator)
      delivery = Couriers.active(order.id)

      assert {:ok, _order} = Couriers.order_moved(%{order | status: :cancelled})
      assert %Delivery{status: :cancelled, external_id: nil} = Repo.reload!(delivery)
      assert {:error, :already_searching} = Couriers.find(operator, order)
      assert :ok = perform_job(ClaimLookupWorker, lookup_args(delivery, order))

      assert %Delivery{external_id: "claim-" <> _, status: :cancelled, details: details} =
               Repo.reload!(delivery)

      assert details["lookup_review"] == true
      assert Repo.reload!(order).payment_method == :cash
      refute_enqueued(worker: NoteWorker, args: %{order_id: order.id, note: "card_only"})
      assert {:error, :already_searching} = Couriers.find(operator, order)
      refute_received {:yandex, "/claims/accept", _query, _body}
      assert Agent.get(yandex, & &1.created) == 1
    end

    test "a single claim with another destination order number is not attached", %{yandex: yandex} do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      operator = operator(branch)
      order = order(branch) |> cooking(operator)
      delivery = Couriers.active(order.id)
      args = %{lookup_args(delivery, order) | "started_at" => System.os_time(:second) - 301}

      claim = %{
        "id" => "foreign-claim",
        "route_points" => [%{"type" => "destination", "external_order_id" => "foreign-order"}]
      }

      Agent.update(yandex, &Map.put(&1, :lookup_response, %{"claims" => [claim]}))

      assert {:snooze, _} = perform_job(ClaimLookupWorker, args)

      assert %Delivery{external_id: nil, details: %{"lookup_review" => true}} =
               Repo.reload!(delivery)

      assert {:error, :already_searching} = Couriers.find(operator, order)
    end

    test "the branch poller restores a missing lookup job", %{yandex: yandex} do
      fail_creation(yandex, [:lost, :timeout, :timeout])
      branch = branch()
      order = order(branch) |> cooking(operator(branch))
      delivery = Couriers.active(order.id)
      [scheduled] = all_enqueued(worker: ClaimLookupWorker, args: %{delivery_id: delivery.id})
      Repo.delete!(scheduled)

      delivery
      |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(), -301, :second))
      |> Repo.update!()

      assert :ok = perform_job(PollWorker, %{poller: "yandex_delivery", target: branch.id})
      assert [_] = all_enqueued(worker: ClaimLookupWorker, args: %{delivery_id: delivery.id})
    end

    test "reserving an automatic search and scheduling its request commit together" do
      branch = branch()
      order = order(branch, status: :preparing)
      event_id = Ecto.UUID.generate()

      assert {:error, :rollback} =
               Repo.transaction(fn ->
                 assert {:ok, _order} = Couriers.order_moved(order, event_id)
                 assert %Delivery{id: ^event_id, external_id: nil} = Couriers.active(order.id)
                 assert_enqueued(worker: ClaimRequestWorker, args: %{delivery_id: event_id})
                 refute_received {:yandex, "/claims/create", _query, _body}
                 Repo.rollback(:rollback)
               end)

      refute Couriers.active(order.id)
      refute_enqueued(worker: ClaimRequestWorker, args: %{delivery_id: event_id})
      refute_received {:yandex, "/claims/create", _query, _body}
    end

    test "a restarted request worker reconciles a transmission interrupted after create", %{
      yandex: yandex
    } do
      branch = branch()
      order = order(branch, status: :preparing)
      event_id = Ecto.UUID.generate()

      assert {:ok, _} = Repo.transaction(fn -> Couriers.order_moved(order, event_id) end)
      assert %Delivery{id: ^event_id, external_id: nil} = delivery = Couriers.active(order.id)
      assert :ok = ClaimLookupWorker.record_attempt(delivery, @settings.token)

      claim_id = "claim-" <> delivery.id
      Agent.update(yandex, &put_in(&1, [:claims, claim_id], claim(claim_id, "new")))

      assert {:ok, _job} = perform_job(ClaimRequestWorker, %{delivery_id: delivery.id})
      refute_received {:yandex, "/claims/create", _query, _body}
      assert_enqueued(worker: ClaimLookupWorker, args: %{delivery_id: delivery.id})
      assert :ok = perform_job(ClaimLookupWorker, lookup_args(delivery, order))
      assert Repo.reload!(delivery).external_id == claim_id
    end

    defp lookup_args(delivery, order),
      do: %{
        "delivery_id" => delivery.id,
        "number" => order.number,
        "started_at" => System.os_time(:second)
      }
  end

  describe "preorders" do
    test "a cook time inside the window becomes the due time" do
      branch = branch()
      soon = DateTime.utc_now() |> DateTime.add(90, :minute) |> DateTime.truncate(:second)

      order(branch, cook_by: soon) |> cooking(operator(branch))
      assert_received {:yandex, "/claims/create", _query, %{"due" => due}}
      assert {:ok, ^soon, _} = DateTime.from_iso8601(due)
    end

    test "a cook time outside the window is not sent" do
      branch = branch()
      far = DateTime.utc_now() |> DateTime.add(600, :minute) |> DateTime.truncate(:second)

      order(branch, cook_by: far) |> cooking(operator(branch))
      assert_received {:yandex, "/claims/create", _query, body}
      refute Map.has_key?(body, "due")
    end
  end

  describe "delivery estimate" do
    test "shows the cheapest offer and the loss against the delivery paid by the customer" do
      branch = branch()
      staff = operator(branch)
      order = order(branch, status: :accepted, delivery_amount: 40_000)

      assert {:ok, estimate} = Couriers.estimate(staff, order)
      assert estimate.price == 67_300
      assert estimate.loss == 27_300
      assert_received {:yandex, "/offers/calculate", _query, body}
      assert [%{"id" => 1}, %{"id" => 2}] = body["route_points"]
      assert body["requirements"]["taxi_classes"] == ["courier"]
      refute Map.has_key?(body["requirements"], "due")
      refute_received {:yandex, "/claims/create", _query, _body}
    end

    test "there is no loss when the customer pays enough" do
      branch = branch()
      order = order(branch, status: :accepted, delivery_amount: 80_000)

      assert {:ok, %{loss: 0}} = Couriers.estimate(operator(branch), order)
    end

    test "a preorder inside the window sends the due time" do
      branch = branch()
      soon = DateTime.utc_now() |> DateTime.add(90, :minute) |> DateTime.truncate(:second)
      order = order(branch, status: :accepted, cook_by: soon)

      assert {:ok, _estimate} = Couriers.estimate(operator(branch), order)
      assert_received {:yandex, "/offers/calculate", _query, %{"requirements" => %{"due" => due}}}
      assert {:ok, ^soon, _} = DateTime.from_iso8601(due)
    end

    test "is not available for our own couriers" do
      branch = branch(@settings, %{source: :staff, search: :preparing})

      assert {:error, :not_available} =
               Couriers.estimate(operator(branch), order(branch, status: :accepted))

      refute_received {:yandex, "/offers/calculate", _query, _body}
    end
  end

  describe "order readiness" do
    test "the claim asks to be notified and gets the readiness when the kitchen is done" do
      branch = branch()
      staff = operator(branch)
      order = order(branch) |> cooking(staff)
      delivery = Couriers.active(order.id)
      assert_received {:yandex, "/claims/create", _query, body}
      assert [%{"should_notify_on_order_readiness" => true}, _destination] = body["route_points"]
      refute_received {:yandex, "/claims/set-point-ready", _query, _body}

      {:ok, _order} = Orders.advance_order(order, :ready, {:staff, staff})
      deliver_events()

      claim_id = delivery.external_id
      assert_received {:yandex, "/claims/set-point-ready", %{"claim_id" => ^claim_id}, body}
      assert body == %{"visit_order" => 1}
    end

    test "nothing is called without an active claim" do
      branch = branch()
      staff = operator(branch)
      order = order(branch)
      {:ok, order} = Orders.advance_order(order, :accepted, {:staff, staff})
      {:ok, _order} = Orders.advance_order(order, :preparing, {:staff, staff})
      deliver_events()
      Couriers.active(order.id) |> then(&Couriers.give_up/1)

      order = Repo.reload!(order)
      {:ok, _order} = Orders.advance_order(order, :ready, {:staff, staff})
      deliver_events()
      refute_received {:yandex, "/claims/set-point-ready", _query, _body}
    end
  end

  describe "calling a courier" do
    test "creates a claim when cooking begins and switches cash to card" do
      branch = branch()
      order = order(branch) |> cooking(operator(branch))

      assert %Delivery{provider: :yandex, status: :searching} =
               delivery = Couriers.active(order.id)

      assert delivery.external_id == "claim-" <> delivery.id
      assert delivery.details["status"] == "new"

      assert_received {:yandex, "/claims/create", %{"request_id" => request_id}, body}
      assert request_id == delivery.id

      assert [source, destination] = body["route_points"]
      assert source["address"]["coordinates"] == [65.53, 57.15]

      assert source["contact"] == %{
               "name" => "Центральный",
               "phone" => "+73452000000",
               "email" => "kitchen@example.com"
             }

      assert destination["address"]["fullname"] == "Тюмень, ул Республики, 10"
      assert destination["address"]["sflat"] == "48"
      assert destination["contact"] == %{"name" => "Анна", "phone" => "+79001112233"}
      assert destination["external_order_id"] == order.number
      assert destination["payment_on_delivery"] == %{"payment_method" => "card"}
      assert body["client_requirements"] == %{"taxi_class" => "courier"}
      refute Map.has_key?(body, "auto_accept")

      assert [%{"cost_value" => "300.00", "quantity" => 2, "fiscalization" => fiscal}] =
               body["items"]

      assert fiscal == %{"vat_code_str" => "vat_none", "item_type" => "product"}

      assert Repo.reload!(order).payment_method == :card_offline
      assert_enqueued(worker: NoteWorker, args: %{order_id: order.id, note: "card_only"})
      assert_enqueued(worker: PollWorker, args: %{poller: "yandex_delivery", target: branch.id})
    end

    test "auto accept goes into the claim when it is enabled" do
      branch = branch(%{@settings | auto_accept: true})
      order(branch) |> cooking(operator(branch))

      assert_received {:yandex, "/claims/create", _query, %{"auto_accept" => true}}
    end

    test "online orders are not paid to the courier" do
      branch = branch()
      order(branch, payment_method: :online) |> cooking(operator(branch))

      assert_received {:yandex, "/claims/create", _query, body}
      refute Map.has_key?(Enum.at(body["route_points"], 1), "payment_on_delivery")
      refute Map.has_key?(hd(body["items"]), "fiscalization")
      refute_enqueued(worker: NoteWorker)
    end

    test "fits the item prices to the total after a discount" do
      branch = branch()
      order(branch, total_amount: 50_050, delivery_amount: 10_000) |> cooking(operator(branch))

      assert_received {:yandex, "/claims/create", _query, body}

      assert [goods, delivery] = body["items"]
      assert goods["cost_value"] == "400.50" and goods["quantity"] == 1
      assert delivery["cost_value"] == "100.00"
      assert delivery["fiscalization"]["item_type"] == "service"
    end

    test "a branch without settings gets no claim" do
      branch = branch(%Settings{})
      operator = operator(branch)
      order = order(branch) |> cooking(operator)

      refute_received {:yandex, "/claims/create", _query, _body}
      assert Couriers.active(order.id) == nil
      assert {:error, :not_configured} = Couriers.find(operator, Repo.reload!(order))
    end
  end

  describe "following the claim" do
    setup %{yandex: yandex} do
      branch = branch()
      operator = operator(branch)
      order = order(branch) |> cooking(operator)
      delivery = Couriers.active(order.id)
      %{branch: branch, operator: operator, order: order, delivery: delivery, yandex: yandex}
    end

    test "accepts the estimated claim and keeps the cursor", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "ready_for_approval")

      assert :ok = poll(ctx.branch)

      assert_received {:yandex, "/claims/accept", %{"claim_id" => claim_id}, %{"version" => 3}}
      assert claim_id == ctx.delivery.external_id
      assert %Delivery{status: :searching} = Couriers.active(ctx.order.id)
      assert %Journal{cursor: "cursor-1"} = Repo.get(Journal, ctx.branch.id)
      assert_received {:yandex, "/claims/journal", _query, %{}}

      assert :ok = poll(ctx.branch)
      assert_received {:yandex, "/claims/journal", _query, %{"cursor" => "cursor-1"}}
    end

    test "an assigned claim gets the arrival time of the next point", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found")

      assert :ok = poll(ctx.branch)

      assert_received {:yandex, "/claims/points-eta", _query, _body}

      assert %Delivery{details: %{"point_eta" => "2026-07-17T08:40:00Z"}} =
               Couriers.active(ctx.order.id)
    end

    test "a claim still being searched is not asked for the arrival time", ctx do
      assert :ok = poll(ctx.branch)
      refute_received {:yandex, "/claims/points-eta", _query, _body}
    end

    test "the poller keeps polling while claims are active and is started by cron", ctx do
      assert :ok = poll(ctx.branch)

      assert_enqueued(
        worker: PollWorker,
        args: %{poller: "yandex_delivery", target: ctx.branch.id}
      )

      Repo.delete_all(Oban.Job)
      assert :ok = perform_job(PollWorker, %{poller: "yandex_delivery"})

      assert_enqueued(
        worker: PollWorker,
        args: %{poller: "yandex_delivery", target: ctx.branch.id}
      )

      assert {:error, :unknown_poller} = perform_job(PollWorker, %{poller: "nope", target: "x"})
    end

    test "claim requests go to the journal with the branch and the order", ctx do
      poll(ctx.branch)

      requests = Delivest.Integrations.Journal.list(:yandex_delivery, ctx.branch.id)
      assert Enum.any?(requests, &(&1.url =~ "/claims/create" and &1.order_id == ctx.order.id))
      assert Enum.any?(requests, &(&1.url =~ "/claims/journal" and &1.status == 200))
    end

    test "shows the courier, then moves the order on pickup and handover", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found", %{
        "performer_info" => %{
          "courier_name" => "Иван",
          "car_model" => "Kia Rio",
          "car_number" => "А001АА72"
        }
      })

      poll(ctx.branch)

      assert %Delivery{status: :assigned, details: details} = Couriers.active(ctx.order.id)
      assert details["performer"] == %{"name" => "Иван", "car" => "Kia Rio, А001АА72"}
      assert details["phone"] == "+79000000001,,0163"
      assert details["tracking_url"] == "https://b"
      assert details["price"] == "250.00"
      assert_received {:yandex, "/driver-voiceforwarding", _query, %{"point_id" => 11}}

      {:ok, _order} =
        Orders.advance_order(Repo.reload!(ctx.order), :ready, {:staff, ctx.operator})

      set_status(ctx.yandex, ctx.delivery.external_id, "pickuped")
      poll(ctx.branch)

      assert %Order{status: :delivering} = Repo.reload!(ctx.order)
      assert %Delivery{status: :picked_up} = Couriers.active(ctx.order.id)

      set_status(ctx.yandex, ctx.delivery.external_id, "delivered_finish")
      assert :ok = poll(ctx.branch)

      assert %Order{status: :completed} = Repo.reload!(ctx.order)
      assert %Delivery{status: :delivered} = Repo.reload!(ctx.delivery)

      sources =
        OrderTransition
        |> where([t], t.order_id == ^ctx.order.id and t.source == :delivery)
        |> select([t], t.to)
        |> Repo.all()

      assert sources == [:delivering, :completed]
      assert YandexDelivery.poll(ctx.branch.id) == :done
    end

    test "manual pickup and handover survive late claim updates", ctx do
      {:ok, ready} = Orders.advance_order(ctx.order, :ready, {:staff, ctx.operator})

      assert {:ok, %Order{status: :delivering}} =
               Orders.advance_order(ready, :delivering, {:staff, ctx.operator},
                 delivery_id: ctx.delivery.id,
                 reason: "Фактически забрал курьер"
               )

      assert %Delivery{status: :picked_up} = Repo.reload!(ctx.delivery)
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found")
      poll(ctx.branch)
      assert %Order{status: :delivering} = Repo.reload!(ctx.order)

      assert %Delivery{status: :picked_up, details: %{"status" => "performer_found"}} =
               Repo.reload!(ctx.delivery)

      assert {:ok, %Order{status: :completed}} =
               Orders.advance_order(Repo.reload!(ctx.order), :completed, {:staff, ctx.operator},
                 delivery_id: ctx.delivery.id,
                 reason: "Клиент подтвердил вручение"
               )

      deliver_events()

      assert %Delivery{status: :picked_up, details: %{"manual_delivered" => true}} =
               Repo.reload!(ctx.delivery)

      set_status(ctx.yandex, ctx.delivery.external_id, "delivered_finish")
      poll(ctx.branch)
      assert %Order{status: :completed} = Repo.reload!(ctx.order)

      assert %Delivery{status: :delivered, details: %{"status" => "delivered_finish"}} =
               Repo.reload!(ctx.delivery)

      transitions =
        OrderTransition
        |> where([t], t.order_id == ^ctx.order.id and t.to == :completed)
        |> Repo.all()

      assert length(transitions) == 1
      refute_received {:yandex, "/claims/cancel", _, _}
    end

    test "older claim state does not replace the latest provider state", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found", %{"revision" => 3})
      poll(ctx.branch)
      assert %Delivery{status: :assigned} = Repo.reload!(ctx.delivery)

      set_status(ctx.yandex, ctx.delivery.external_id, "accepted", %{"revision" => 2})
      poll(ctx.branch)

      assert %Delivery{status: :assigned, details: %{"status" => "performer_found"}} =
               Repo.reload!(ctx.delivery)
    end

    test "stored claims without a revision still reject regressive reports", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found")
      poll(ctx.branch)
      assert %Delivery{status: :assigned, details: known} = Repo.reload!(ctx.delivery)
      refute Map.has_key?(known, "provider_revision")

      set_status(ctx.yandex, ctx.delivery.external_id, "accepted")
      poll(ctx.branch)

      assert %Delivery{status: :assigned, details: ^known} = Repo.reload!(ctx.delivery)
    end

    test "returned claim closes without changing the completed manual order", ctx do
      {:ok, ready} = Orders.advance_order(ctx.order, :ready, {:staff, ctx.operator})

      {:ok, carrying} =
        Orders.advance_order(ready, :delivering, {:staff, ctx.operator},
          delivery_id: ctx.delivery.id,
          reason: "Фактический забор"
        )

      {:ok, _} =
        Orders.advance_order(carrying, :completed, {:staff, ctx.operator},
          delivery_id: ctx.delivery.id,
          reason: "Фактическое вручение"
        )

      deliver_events()
      set_status(ctx.yandex, ctx.delivery.external_id, "returned_finish")
      poll(ctx.branch)

      assert %Order{status: :completed} = Repo.reload!(ctx.order)

      assert %Delivery{status: :failed, details: %{"status" => "returned_finish"}} =
               Repo.reload!(ctx.delivery)

      refute_received {:yandex, "/claims/cancel", _, _}
    end

    test "late provider failure after manual pickup does not cancel the claim", ctx do
      {:ok, ready} = Orders.advance_order(ctx.order, :ready, {:staff, ctx.operator})

      {:ok, _} =
        Orders.advance_order(ready, :delivering, {:staff, ctx.operator},
          delivery_id: ctx.delivery.id,
          reason: "Забор подтверждён"
        )

      set_status(ctx.yandex, ctx.delivery.external_id, "failed")
      poll(ctx.branch)

      assert %Order{status: :delivering} = Repo.reload!(ctx.order)

      assert %Delivery{status: :failed, details: %{"status" => "failed"}} =
               Repo.reload!(ctx.delivery)

      refute_received {:yandex, "/claims/cancel", _, _}
    end

    test "records a verified destination timestamp once after provider completion", ctx do
      actual = DateTime.utc_now() |> DateTime.to_iso8601()

      set_status(ctx.yandex, ctx.delivery.external_id, "delivered_finish", %{
        "route_points" => [
          %{"id" => 11, "type" => "source"},
          %{
            "id" => 99,
            "type" => "destination",
            "external_order_id" => "another-order",
            "visit_status" => "visited",
            "visited_at" => %{"actual" => actual}
          },
          %{
            "id" => 12,
            "type" => "destination",
            "external_order_id" => ctx.order.number,
            "visit_status" => "visited",
            "visited_at" => %{"actual" => actual}
          }
        ]
      })

      assert {:ok, _} = YandexDelivery.sync(ctx.delivery, @settings)

      assert %Order{status: :completed, delivery_actual_source: "yandex_delivery"} =
               Repo.reload!(ctx.order)

      assert %ActualEvent{event_id: event_id} =
               Repo.get_by(ActualEvent, order_id: ctx.order.id)

      assert event_id == "#{ctx.delivery.external_id}:12"

      assert {:ok, _} = YandexDelivery.sync(Repo.reload!(ctx.delivery), @settings)
      assert Repo.aggregate(ActualEvent, :count, :id) == 1
    end

    test "does not turn an ETA into a verified actual event", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "delivered_finish", %{
        "route_points" => [
          %{
            "id" => 12,
            "type" => "destination",
            "external_order_id" => ctx.order.number,
            "visit_status" => "visited",
            "visited_at" => %{"expected" => DateTime.utc_now() |> DateTime.to_iso8601()}
          }
        ]
      })

      assert :ok = poll(ctx.branch)
      assert %Order{status: :completed, delivered_at: nil} = Repo.reload!(ctx.order)
      assert Repo.aggregate(ActualEvent, :count, :id) == 0
    end

    test "ignores a destination for another order", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "delivered_finish", %{
        "route_points" => [
          %{
            "id" => 12,
            "type" => "destination",
            "external_order_id" => "other",
            "visit_status" => "visited",
            "visited_at" => %{"actual" => DateTime.to_iso8601(DateTime.utc_now())}
          }
        ]
      })

      assert :ok = poll(ctx.branch)
      assert %Order{status: :completed, delivered_at: nil} = Repo.reload!(ctx.order)
      assert Repo.aggregate(ActualEvent, :count, :id) == 0
    end

    test "keeps the claim retryable when a verified timestamp cannot be stored", ctx do
      Orders.subscribe(ctx.branch.id)
      order_id = ctx.order.id
      invalid = DateTime.add(ctx.order.inserted_at, -60, :second) |> DateTime.to_iso8601()

      set_status(ctx.yandex, ctx.delivery.external_id, "delivered_finish", %{
        "route_points" => [
          %{
            "id" => 12,
            "type" => "destination",
            "external_order_id" => ctx.order.number,
            "visit_status" => "visited",
            "visited_at" => %{"actual" => invalid}
          }
        ]
      })

      assert {:error, :not_eligible} = YandexDelivery.sync(ctx.delivery, @settings)
      assert %Order{status: :preparing, delivered_at: nil} = Repo.reload!(ctx.order)
      assert %Delivery{status: :searching} = Couriers.active(ctx.order.id)
      assert Repo.aggregate(ActualEvent, :count, :id) == 0

      refute_received {Orders, [:order, :updated], %Order{id: ^order_id}}
    end

    test "a pickup before the kitchen marks it ready still moves the order", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "pickuped")
      poll(ctx.branch)

      assert %Order{status: :delivering} = Repo.reload!(ctx.order)
      assert %Delivery{status: :picked_up} = Couriers.active(ctx.order.id)
    end

    test "calls a new courier when none was found", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_not_found")
      poll(ctx.branch)

      assert %Delivery{status: :failed, close_reason: :not_found} = Repo.reload!(ctx.delivery)
      assert %Delivery{status: :searching} = next = Couriers.active(ctx.order.id)
      assert next.id != ctx.delivery.id
      assert Agent.get(ctx.yandex, & &1.created) == 2
      refute_received {:yandex, "/claims/cancel", _query, _body}
    end

    test "stops calling after three lost claims", ctx do
      for _attempt <- 1..3 do
        delivery = Couriers.active(ctx.order.id)
        set_status(ctx.yandex, delivery.external_id, "performer_not_found")
        poll(ctx.branch)
      end

      assert Couriers.active(ctx.order.id) == nil
      assert Agent.get(ctx.yandex, & &1.created) == 3
    end

    test "a cancelled order cancels the claim", ctx do
      {:ok, _order} =
        Orders.cancel_order(Repo.reload!(ctx.order), {:staff, ctx.operator}, %{
          "cancel_reason" => "other"
        })

      deliver_events()

      assert_received {:yandex, "/claims/cancel", _query,
                       %{"cancel_state" => "free", "version" => 3}}

      assert %Delivery{status: :cancelled, close_reason: :order_cancelled} =
               Repo.reload!(ctx.delivery)
    end

    test "a paid cancel waits for the operator", ctx do
      Agent.update(ctx.yandex, &Map.put(&1, :cancel_state, "paid"))

      {:ok, order} =
        Orders.cancel_order(Repo.reload!(ctx.order), {:staff, ctx.operator}, %{
          "cancel_reason" => "other"
        })

      deliver_events()
      refute_received {:yandex, "/claims/cancel", _query, _body}
      assert %Delivery{status: :searching} = delivery = Repo.reload!(ctx.delivery)
      assert delivery.details["cancel_price"] == 15_000
      assert Couriers.cancel_pending(Repo.preload(order, :deliveries, force: true)) == 15_000

      assert {:ok, _order} = Couriers.order_moved(order)
      refute_received {:yandex, "/claims/cancel", _query, _body}

      assert {:ok, _delivery} = Couriers.confirm_cancel(ctx.operator, order)
      assert_received {:yandex, "/claims/cancel", _query, %{"cancel_state" => "paid"}}

      assert %Delivery{status: :cancelled, close_reason: :order_cancelled} =
               Repo.reload!(ctx.delivery)
    end

    test "a claim cancelled at yandex closes the attempt", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "cancelled")
      poll(ctx.branch)

      assert %Delivery{status: :cancelled, close_reason: :provider_cancelled} =
               Repo.reload!(ctx.delivery)

      refute_received {:yandex, "/claims/cancel", _query, _body}
    end

    test "a timeout in either cancel request leaves the original delivery active", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found")
      assert :ok = poll(ctx.branch)
      order = Repo.reload!(ctx.order)
      assert %Delivery{id: id, status: :assigned} = Couriers.active(order.id)
      assert id == ctx.delivery.id

      for failure <- [:cancel_state, :cancel_response] do
        Agent.update(ctx.yandex, &Map.put(&1, failure, :timeout))
        assert {:error, _reason} = Couriers.unassign(ctx.operator, order)
        assert %Delivery{id: ^id, status: :assigned} = Couriers.active(order.id)
        assert {:error, :already_searching} = Couriers.find(ctx.operator, order)
        assert Agent.get(ctx.yandex, & &1.created) == 1
        Agent.update(ctx.yandex, &Map.delete(&1, failure))
      end

      set_status(ctx.yandex, ctx.delivery.external_id, "cancelled")
      assert {:ok, %Delivery{id: replacement}} = Couriers.unassign(ctx.operator, order)
      assert replacement != id
      deliver_events()
      assert Agent.get(ctx.yandex, & &1.created) == 2
    end

    test "a paid or unconfirmed cancellation does not allow assigning another courier", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found")
      assert :ok = poll(ctx.branch)
      order = Repo.reload!(ctx.order)
      branch = ctx.branch
      {:ok, _} = Delivest.Features.configure("couriers", :franchise, true, actor: "test")

      {:ok, _} =
        Delivest.Features.configure("couriers", {:branch, branch.id}, true, actor: "test")

      courier =
        insert(:staff, role: build(:role, permissions: ["orders.deliver"]), branches: [branch])

      Agent.update(ctx.yandex, &Map.put(&1, :cancel_state, "paid"))
      assert {:error, {:paid_cancel, 15_000}} = Couriers.assign(ctx.operator, order, courier.id)
      refute_received {:yandex, "/claims/cancel", _query, _body}

      Agent.update(
        ctx.yandex,
        &(&1 |> Map.delete(:cancel_state) |> Map.put(:cancel_response, :inappropriate))
      )

      assert {:error, :courier_cancel_unconfirmed} =
               Couriers.assign(ctx.operator, order, courier.id)

      assert %Delivery{provider: :yandex, status: :assigned} = Couriers.active(order.id)
      assert Agent.get(ctx.yandex, & &1.created) == 1
    end

    test "a provider delivery that already arrived cannot be cancelled for replacement", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "performer_found")
      assert :ok = poll(ctx.branch)
      order = Repo.reload!(ctx.order)

      for delivered <- ["delivered", "delivered_finish"] do
        set_status(ctx.yandex, ctx.delivery.external_id, delivered)
        assert {:error, :courier_already_delivered} = Couriers.unassign(ctx.operator, order)
        assert %Delivery{status: :assigned} = Couriers.active(order.id)
        refute_received {:yandex, "/claims/cancel", _query, _body}
        assert Agent.get(ctx.yandex, & &1.created) == 1
      end

      assert {:ok, _order} = Couriers.order_moved(%{order | status: :completed})
      assert %Delivery{status: :delivered} = Repo.reload!(ctx.delivery)
    end

    test "cancelling while the courier holds the order does not release the claim", ctx do
      claim_id = ctx.delivery.external_id
      set_status(ctx.yandex, claim_id, "performer_found")
      assert :ok = poll(ctx.branch)
      order = Repo.reload!(ctx.order)
      assert %Delivery{id: id, status: :assigned} = Couriers.active(order.id)

      set_status(ctx.yandex, claim_id, "cancelled_with_items_on_hands")
      assert {:error, :courier_cancel_unconfirmed} = Couriers.unassign(ctx.operator, order)
      assert %Delivery{id: ^id, status: :assigned} = Couriers.active(order.id)

      set_status(ctx.yandex, claim_id, "pickuped")
      assert :ok = poll(ctx.branch)
      assert %Delivery{id: ^id, status: :picked_up} = Couriers.active(order.id)

      set_status(ctx.yandex, claim_id, "cancelled_with_items_on_hands")
      assert :ok = poll(ctx.branch)

      assert %Delivery{
               id: ^id,
               status: :picked_up,
               details: %{"status" => "cancelled_with_items_on_hands"}
             } = active = Couriers.active(order.id)

      assert {:error, :courier_cancel_unconfirmed} = YandexDelivery.cancel(active)
      assert {:error, :already_searching} = Couriers.find(ctx.operator, order)
      refute_received {:yandex, "/claims/cancel", _query, _body}
      assert Agent.get(ctx.yandex, & &1.created) == 1

      set_status(ctx.yandex, claim_id, "returned_finish")
      assert :ok = poll(ctx.branch)
      assert Couriers.active(order.id) == nil
    end

    test "a returning courier is flagged", ctx do
      set_status(ctx.yandex, ctx.delivery.external_id, "returning")
      poll(ctx.branch)

      assert YandexDelivery.returning?(Couriers.active(ctx.order.id))
    end
  end

  test "network switch blocks estimates and previously queued lookups without provider calls" do
    branch = branch()
    order = order(branch)

    Repo.insert!(
      %Gate{feature: "integration_yandex_delivery", scope_key: "franchise", enabled: false},
      on_conflict: {:replace, [:enabled]},
      conflict_target: [:feature, :scope_key]
    )

    assert {:error, :not_configured} = YandexDelivery.estimate(order)

    assert {:cancel, :disabled} =
             perform_job(ClaimLookupWorker, %{
               "delivery_id" => Ecto.UUID.generate(),
               "number" => order.number,
               "started_at" => System.os_time(:second)
             })

    refute_received {:yandex, _, _, _}
  end

  test "settings keep the token when it is left blank" do
    branch = branch()

    staff =
      insert(:staff, role: build(:role, permissions: ["integrations.update"]), branches: [branch])
      |> Repo.preload([:role, :branches])

    assert {:ok, %Settings{token: "y-token", taxi_class: :express}} =
             YandexDelivery.update_settings(staff, branch.id, %{
               "token" => "",
               "taxi_class" => "express"
             })

    assert {:error, %Ecto.Changeset{}} =
             YandexDelivery.update_settings(staff, branch.id, %{"contact_email" => "nope"})
  end
end
