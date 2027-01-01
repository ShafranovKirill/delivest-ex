defmodule Delivest.Integrations.CrmTest do
  use Delivest.DataCase, async: true
  use Oban.Testing, repo: Delivest.Repo

  import Delivest.Factory
  import ExUnit.CaptureLog

  alias Delivest.Audit.Event
  alias Delivest.Events.Event, as: DomainEvent
  alias Delivest.Integrations.Crm.OrderSubscriber
  alias Delivest.Features
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.{BranchSettings, SyncWorker}
  alias Delivest.Integrations.Crm
  alias Delivest.Integrations.Frontpad
  alias Delivest.Oms
  alias Delivest.Oms.{Carts, Order, Orders}

  defp branch(crm) do
    branch = insert(:branch, is_active: true)
    crm = put_in(crm.frontpad.webhook_token, "token-#{branch.id}")
    Repo.insert!(%BranchInfo{branch_id: branch.id, crm: crm})
    branch
  end

  defp frontpad(enabled?) do
    %BranchSettings{
      enabled: enabled?,
      provider: :frontpad,
      frontpad: %Frontpad.Settings{
        api_key: "key",
        affiliate: "3",
        webhook_token: "hook-token",
        statuses: %Frontpad.StatusCodes{
          preparing: "2",
          delivering: "4",
          completed: "5",
          cancelled: "6"
        }
      }
    }
  end

  defp place_order(branch, product_attrs \\ [external_id: "fp-1"]) do
    product = insert_branch_product(branch.id, [price: 100] ++ product_attrs)
    {:ok, cart} = Carts.create_cart(%{session_id: "crm-#{branch.id}", branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id, 1)

    Oms.create_order(%{
      "cart_id" => cart.id,
      "branch_id" => branch.id,
      "fulfillment_type" => "pickup",
      "payment_method" => "cash"
    })
  end

  defp stub_frontpad(response),
    do: Req.Test.stub(Delivest.HTTP.Client, &Req.Test.json(&1, response))

  defp sync(order) do
    generation = Crm.get_branch_settings(order.branch_id).generation

    perform_job(SyncWorker, %{
      "order_id" => order.id,
      "branch_id" => order.branch_id,
      "generation" => generation
    })
  end

  test "branch without crm keeps orders in the app" do
    assert {:ok, %Order{status: :created, crm: nil}} = place_order(branch(frontpad(false)))
    refute_enqueued(worker: SyncWorker)
  end

  test "crm branch hands the order to the chosen crm through the created event" do
    assert {:ok, %Order{status: :created} = order} = place_order(branch(frontpad(true)))
    assert %{provider: "frontpad", status: "pending"} = order.crm
    refute_enqueued(worker: SyncWorker)

    assert [%DomainEvent{} = event] =
             Repo.all(
               from(e in DomainEvent,
                 where: e.aggregate_id == ^order.id and e.type == "order.created"
               )
             )

    # The committed event survives even if no process receives a PubSub message.
    deliver_events()
    assert_enqueued(worker: SyncWorker, queue: :crm, args: %{"order_id" => order.id})
    assert {:ok, _} = OrderSubscriber.handle(event)
    assert {:ok, _} = OrderSubscriber.handle(event)

    assert 1 ==
             Repo.aggregate(
               from(j in Oban.Job,
                 where: j.worker == ^Oban.Worker.to_string(SyncWorker),
                 where: fragment("?->>'order_id' = ?", j.args, ^order.id)
               ),
               :count
             )
  end

  test "turning Frontpad off routes new app and staff orders locally and restores CRM routing on enable" do
    branch = branch(frontpad(true))
    staff = insert(:staff, role: build(:role, permissions: ["admin"]), branches: [branch])
    assert {:ok, %Order{crm: %{provider: "frontpad"}}} = place_order(branch)

    assert {:ok, _} = Features.configure("integration_frontpad", :franchise, false, actor: "test")
    refute Crm.effective_managed?(%Order{crm: nil})

    assert {:ok, %Order{status: :created, crm: nil} = local_app} =
             place_order(branch, external_id: "fp-off-app")

    product = insert_branch_product(branch.id, price: 100, external_id: "fp-off-staff")
    {:ok, cart} = Carts.create_cart(%{branch_id: branch.id})
    {:ok, _, _} = Carts.add_item(cart.id, product.id, 1)

    assert {:ok, %Order{status: :accepted, crm: nil} = local_staff} =
             Oms.create_order(
               %{
                 "cart_id" => cart.id,
                 "branch_id" => branch.id,
                 "fulfillment_type" => "pickup",
                 "payment_method" => "cash"
               },
               source: "staff",
               auto_accept: true,
               actor: staff
             )

    deliver_events()
    refute_enqueued(worker: SyncWorker)
    assert {:ok, accepted} = Orders.advance_order(local_app, :accepted, {:staff, staff})
    assert {:ok, completed} = Orders.advance_order(accepted, :completed, :system)
    assert completed.crm == nil

    assert {:ok, _} =
             Features.configure("integration_frontpad", :franchise, true,
               actor: "test",
               selected_integration_branches: true
             )

    assert {:ok, %Order{crm: %{provider: "frontpad", status: "pending"}}} =
             place_order(branch, external_id: "fp-on-again")

    assert Repo.reload!(local_app).crm == nil
    assert Repo.reload!(local_staff).crm == nil
    refute_enqueued(worker: SyncWorker, args: %{"order_id" => local_app.id})
    refute_enqueued(worker: SyncWorker, args: %{"order_id" => local_staff.id})
  end

  test "old pending and sent Frontpad orders become manually operable while off without losing CRM metadata" do
    branch = branch(frontpad(true))
    staff = insert(:staff, role: build(:role, permissions: ["admin"]), branches: [branch])
    unauthorized = insert(:staff, role: build(:role, permissions: []), branches: [branch])

    for crm_status <- ["pending", "sent"] do
      {:ok, order} = place_order(branch, external_id: "fp-#{crm_status}")

      order =
        order
        |> Order.crm_changeset(%{status: crm_status, external_id: "remote-#{crm_status}"})
        |> Repo.update!()

      assert Crm.effective_managed?(order)
      refute Orders.client_cancellable?(order, true)
      assert {:error, :order_locked} = Orders.advance_order(order, :accepted, {:staff, staff})

      assert {:ok, _} =
               Features.configure("integration_frontpad", :franchise, false, actor: "test")

      refute Crm.effective_managed?(order)
      assert Orders.client_cancellable?(order, true)
      assert {:error, :forbidden} = Orders.advance_order(order, :accepted, {:staff, unauthorized})

      assert {:ok, edited} =
               Orders.update_payment_method(order, %{"payment_method" => "card_offline"}, staff)

      assert edited.payment_method == :card_offline

      {:ok, draft} = Orders.create_draft_cart(edited)

      assert {:ok, updated} =
               Orders.update_order(edited, %{"cart_id" => draft.id, "comment" => "manual"},
                 actor: staff
               )

      assert updated.comment == "manual"
      assert {:ok, accepted} = Orders.advance_order(updated, :accepted, {:staff, staff})
      assert {:ok, completed} = Orders.advance_order(accepted, :completed, :system)
      external_id = "remote-#{crm_status}"

      assert %{provider: "frontpad", status: ^crm_status, external_id: ^external_id} =
               Repo.reload!(completed).crm

      deliver_events()
      refute_enqueued(worker: SyncWorker, args: %{"order_id" => order.id})

      assert {:ok, _} =
               Features.configure("integration_frontpad", :franchise, true,
                 actor: "test",
                 selected_integration_branches: true
               )

      assert Crm.effective_managed?(Repo.reload!(completed))
      refute Orders.client_cancellable?(order, true)
    end
  end

  test "unknown CRM provider stays locked while known integration is off" do
    assert Crm.effective_managed?(%Order{crm: %{provider: "unknown_provider"}})
    assert Crm.effective_managed?(%Order{crm: %{}})
    assert Crm.effective_managed?(%Order{crm: %{provider: "frontpad"}})

    assert {:ok, _} = Features.configure("integration_frontpad", :franchise, false, actor: "test")

    refute Crm.effective_managed?(%Order{crm: %{provider: "frontpad"}})
    assert Crm.effective_managed?(%Order{crm: %{provider: "unknown_provider"}})
  end

  test "successful delivery stores the crm order id, number and warnings" do
    {:ok, order} = place_order(branch(frontpad(true)))

    stub_frontpad(%{
      "result" => "success",
      "order_id" => "555",
      "order_number" => "143",
      "warnings" => %{"invalid_datetime" => "too_long_period"}
    })

    assert :ok = sync(order)

    assert %{
             status: "sent",
             external_id: "555",
             external_number: "143",
             warnings: %{"invalid_datetime" => "too_long_period"},
             attempts: 1
           } = Repo.reload!(order).crm

    assert [%Event{action: "order.sent_to_crm"}] =
             Repo.all(from(e in Event, where: e.action == "order.sent_to_crm"))
  end

  test "a second worker cannot submit an order while the first request is in flight" do
    {:ok, order} = place_order(branch(frontpad(true)))
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(test_pid, {:crm_request_started, self()})

      receive do
        :finish_crm_request -> Req.Test.json(conn, %{"result" => "success", "order_id" => "555"})
      after
        5_000 -> flunk("CRM request was not released")
      end
    end)

    task = Task.async(fn -> sync(order) end)
    assert_receive {:crm_request_started, request_pid}
    assert Repo.reload!(order).crm.status == "sending"
    assert {:cancel, :already_sending} = sync(order)
    send(request_pid, :finish_crm_request)
    assert :ok = Task.await(task)
    assert Repo.reload!(order).crm.status == "sent"
  end

  test "dropped items raise an alert, tags only stay in the warnings" do
    {:ok, order} = place_order(branch(frontpad(true)))

    stub_frontpad(%{
      "result" => "success",
      "order_id" => "556",
      "warnings" => %{"invalid_product_keys" => [0]}
    })

    assert :ok = sync(order)
    assert %{status: "sent", alert: alert} = Repo.reload!(order).crm
    assert alert =~ "fp-1"

    {:ok, other} = place_order(branch(frontpad(true)))

    stub_frontpad(%{
      "result" => "success",
      "order_id" => "557",
      "warnings" => %{"invalid_tags" => [0]}
    })

    assert :ok = sync(other)
    assert %{status: "sent", alert: nil} = Repo.reload!(other).crm
  end

  test "a lost answer is not retried and asks the operator" do
    {:ok, order} = place_order(branch(frontpad(true)))
    Req.Test.stub(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :timeout))

    assert {:cancel, _reason} = sync(order)
    assert %{status: "unknown", alert: alert} = Repo.reload!(order).crm
    assert alert =~ order.number
  end

  test "a refused connection is retried" do
    {:ok, order} = place_order(branch(frontpad(true)))
    Req.Test.stub(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :econnrefused))

    assert {:error, _reason} = sync(order)
    assert %{status: "pending"} = Repo.reload!(order).crm
  end

  test "a server error is not retried" do
    {:ok, order} = place_order(branch(frontpad(true)))

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{"phone" => "79990002183", "address" => "private-address-marker"})
    end)

    log =
      capture_log(fn ->
        assert {:cancel, reason} = sync(order)
        refute inspect(reason) =~ "private-address-marker"
      end)

    assert %{status: "unknown", last_error: error} = Repo.reload!(order).crm
    assert log =~ order.number
    assert error =~ "502"
    refute log <> error =~ "79990002183"
    refute log <> error =~ "private-address-marker"
  end

  test "the operator confirms that the order exists after a lost answer" do
    branch = branch(frontpad(true))
    {:ok, order} = place_order(branch)
    Req.Test.stub(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :timeout))
    sync(order)

    staff = insert(:staff, role: build(:role, permissions: ["orders.update"]), branches: [branch])

    assert {:ok, _order} =
             Crm.resolve_alert(staff, branch.id, order.id, "exists", "321")

    assert %{status: "unknown", external_number: "321", external_id: nil} =
             Repo.reload!(order).crm
  end

  test "a worker stopped after claiming the order does not submit it twice" do
    branch = branch(frontpad(true))
    {:ok, order} = place_order(branch)
    generation = Crm.get_branch_settings(branch.id).generation
    assert {:ok, sending} = Crm.SyncState.claim_sending(order, 1, generation)
    assert sending.crm.status == "sending"

    Req.Test.stub(Delivest.HTTP.Client, fn _ ->
      flunk("must not send without a journaled answer")
    end)

    assert {:cancel, :unknown_outcome} =
             SyncWorker.perform(%Oban.Job{
               attempt: 2,
               args: %{"order_id" => order.id, "generation" => generation}
             })

    assert %{status: "unknown", external_id: nil} = Repo.reload!(order).crm
    assert {:cancel, :order_not_pending} = sync(order)
    assert Repo.reload!(order).total_amount == order.total_amount
  end

  test "a lost worker response recovers the actual ID and rejection from the order journal" do
    branch = branch(frontpad(true))
    {:ok, order} = place_order(branch)
    generation = Crm.get_branch_settings(branch.id).generation
    {:ok, sending} = Crm.SyncState.claim_sending(order, 1, generation)

    stub_frontpad(%{
      "result" => "success",
      "order_id" => 901,
      "order_number" => 17,
      "warnings" => %{"invalid_certificate" => true}
    })

    assert {:ok, _} = Crm.deliver(sending, generation)
    Req.Test.stub(Delivest.HTTP.Client, fn _ -> flunk("must not send again") end)

    assert :ok =
             SyncWorker.perform(%Oban.Job{
               attempt: 2,
               args: %{"order_id" => order.id, "generation" => generation}
             })

    assert %{
             status: :cancelled,
             crm: %{
               external_id: "901",
               external_number: "17",
               warnings: %{"invalid_certificate" => true}
             }
           } = Repo.reload!(order)

    assert {:cancel, :order_not_pending} =
             SyncWorker.perform(%Oban.Job{
               attempt: 3,
               args: %{"order_id" => order.id, "generation" => generation}
             })

    assert 1 == Repo.aggregate(from(o in Order, where: o.id == ^order.id), :count)
  end

  test "temporary crm errors are retried" do
    {:ok, order} = place_order(branch(frontpad(true)))
    stub_frontpad(%{"result" => "error", "error" => "busy"})

    assert {:error, {:frontpad, "busy"}} = sync(order)
    assert %{status: "pending", attempts: 1, last_error: last_error} = Repo.reload!(order).crm
    assert last_error =~ "busy"
  end

  test "rate limit and closed shift postpone delivery without sharing the closed-shift limit" do
    {:ok, order} = place_order(branch(frontpad(true)))

    stub_frontpad(%{"result" => "error", "error" => "requests_limit"})
    assert {:snooze, 60} = sync(order)
    assert %{cash_close_attempts: 0, alert: nil} = Repo.reload!(order).crm

    stub_frontpad(%{"result" => "error", "error" => "cash_close"})
    assert {:snooze, 600} = sync(order)

    assert %{status: "pending", cash_close_attempts: 1, last_error: error} =
             Repo.reload!(order).crm

    assert error =~ "cash_close"

    assert Enum.any?(Delivest.Integrations.Journal.for_order(order.id), fn request ->
             request.status == 200 and inspect(request.response) =~ "cash_close"
           end)
  end

  test "closed cash shift has a finite retry limit and a successful send clears its alert" do
    {:ok, order} = place_order(branch(frontpad(true)))
    stub_frontpad(%{"result" => "error", "error" => "cash_close"})

    for count <- 1..6 do
      assert {:snooze, 600} = sync(order)
      assert %{status: "pending", cash_close_attempts: ^count} = Repo.reload!(order).crm
    end

    assert {:cancel, {:frontpad, "cash_close"}} = sync(order)

    assert %{status: "failed", cash_close_attempts: 7, last_error: error} =
             Repo.reload!(order).crm

    assert error =~ "cash_close"
    assert {:cancel, :order_not_pending} = sync(order)

    staff =
      insert(:staff,
        role: build(:role, permissions: ["orders.update"]),
        branches: [Repo.get!(Delivest.Identity.Branch, order.branch_id)]
      )

    assert {:ok, _} = Crm.resolve_alert(staff, order.branch_id, order.id, "retry_unsent")

    assert %{status: "pending", cash_close_attempts: 0, last_error: nil} =
             Repo.reload!(order).crm

    {:ok, fresh} = place_order(branch(frontpad(true)))
    stub_frontpad(%{"result" => "error", "error" => "cash_close"})
    assert {:snooze, 600} = sync(fresh)
    stub_frontpad(%{"result" => "success", "order_id" => "901", "order_number" => "17"})
    assert :ok = sync(fresh)
    assert %{status: "sent", alert: nil, external_number: "17"} = Repo.reload!(fresh).crm
  end

  test "future preorder waits from 08:12 until physical opening at 10:00" do
    branch = branch(frontpad(true))

    hours =
      Map.new(~w(monday tuesday wednesday thursday friday saturday sunday), fn day ->
        {day,
         %{"enabled" => true, "open" => "10:00", "close" => "22:00", "order_until" => "21:00"}}
      end)

    info = Repo.get_by!(BranchInfo, branch_id: branch.id)
    Repo.update!(Ecto.Changeset.change(info, working_hours: hours, timezone: "Europe/Moscow"))
    Cachex.clear(:branch_cache)
    preorder = %{branch_id: branch.id, cook_by: ~U[2026-12-18 08:30:00Z]}

    assert {:defer, 6480} =
             SyncWorker.cash_close_action(preorder, ~U[2026-12-18 05:12:00Z], 1)

    assert :retry = SyncWorker.cash_close_action(preorder, ~U[2026-12-18 07:00:00Z], 1)
    assert :fail = SyncWorker.cash_close_action(preorder, ~U[2026-12-18 07:00:00Z], 7)
  end

  test "cash_close snoozes a queued preorder until its next opening" do
    branch = branch(frontpad(true))

    local_tomorrow =
      DateTime.utc_now()
      |> DateTime.shift_zone!("Europe/Moscow")
      |> DateTime.to_date()
      |> Date.add(1)

    opening =
      Delivest.LocalTime.naive_to_utc(
        NaiveDateTime.new!(local_tomorrow, ~T[10:00:00]),
        "Europe/Moscow"
      )

    cook_by =
      Delivest.LocalTime.naive_to_utc(
        NaiveDateTime.new!(local_tomorrow, ~T[11:30:00]),
        "Europe/Moscow"
      )

    hours =
      Map.new(
        ~w(monday tuesday wednesday thursday friday saturday sunday),
        &{&1, %{"enabled" => false}}
      )

    special = %{
      Date.to_iso8601(local_tomorrow) => %{
        "enabled" => true,
        "open" => "10:00",
        "close" => "22:00"
      }
    }

    info = Repo.get_by!(BranchInfo, branch_id: branch.id)

    Repo.update!(
      Ecto.Changeset.change(info,
        working_hours: hours,
        special_hours: special,
        timezone: "Europe/Moscow"
      )
    )

    Cachex.clear(:branch_cache)
    {:ok, order} = place_order(branch)
    Repo.update_all(from(o in Order, where: o.id == ^order.id), set: [cook_by: cook_by])
    stub_frontpad(%{"result" => "error", "error" => "cash_close"})

    assert {:snooze, delay} = sync(order)
    assert abs(delay - DateTime.diff(opening, DateTime.utc_now(), :second)) <= 2
    assert %{status: "pending", cash_close_attempts: 0} = Repo.reload!(order).crm

    stub_frontpad(%{"result" => "success", "order_id" => "902", "order_number" => "18"})
    assert :ok = sync(order)
    assert %{status: "sent", external_number: "18"} = Repo.reload!(order).crm
  end

  test "a later preorder survives the current open shift's retry limit" do
    branch = branch(frontpad(true))

    hours =
      Map.new(~w(monday tuesday wednesday thursday friday saturday sunday), fn day ->
        {day, %{"enabled" => true, "open" => "10:00", "close" => "22:00"}}
      end)

    info = Repo.get_by!(BranchInfo, branch_id: branch.id)
    Repo.update!(Ecto.Changeset.change(info, working_hours: hours, timezone: "Europe/Moscow"))
    Cachex.clear(:branch_cache)

    preorder = %{branch_id: branch.id, cook_by: ~U[2026-12-19 08:30:00Z]}
    assert :retry = SyncWorker.cash_close_action(preorder, ~U[2026-12-18 09:00:00Z], 6)

    assert {:defer, 86_400} =
             SyncWorker.cash_close_action(preorder, ~U[2026-12-18 07:00:00Z], 7)
  end

  test "a cancelled pending order is not resumed by the sync worker" do
    {:ok, order} = place_order(branch(frontpad(true)))
    stub_frontpad(%{"result" => "error", "error" => "cash_close"})
    assert {:snooze, 600} = sync(order)

    Repo.update_all(from(o in Order, where: o.id == ^order.id),
      set: [status: :cancelled, cancel_reason: :other]
    )

    Req.Test.stub(Delivest.HTTP.Client, fn _ -> flunk("cancelled order must not be sent") end)

    assert {:cancel, :order_finished} = sync(order)
    assert %{status: "pending", cash_close_attempts: 1} = Repo.reload!(order).crm
  end

  test "closed-shift notice names the branch in the operator's locale" do
    message =
      Gettext.with_locale(DelivestWeb.Gettext, "ru", fn ->
        Delivest.Integrations.Crm.SyncState.cash_closed_alert("Ковров")
      end)

    assert message ==
             "Frontpad отклонил заказ: кассовая смена закрыта. Откройте смену в разделе „Касса“ для филиала „Ковров“"
  end

  test "a recently failed provider is not called again" do
    branch = branch(frontpad(true))
    {:ok, order} = place_order(branch)

    assert {:ok, _status} =
             Delivest.Integrations.Health.report(
               :frontpad,
               branch.id,
               Frontpad,
               {:error, :connection_error}
             )

    assert {:snooze, 60} = sync(order)
    assert %{status: "pending"} = Repo.reload!(order).crm
  end

  test "invalid credentials fail the delivery at once" do
    {:ok, order} = place_order(branch(frontpad(true)))
    stub_frontpad(%{"result" => "error", "error" => "invalid_secret"})

    assert {:cancel, {:frontpad, "invalid_secret"}} = sync(order)
    assert %{status: "failed"} = Repo.reload!(order).crm
  end

  test "rejected credentials stop retries and ask to reconnect" do
    {:ok, order} = place_order(branch(frontpad(true)))
    stub_frontpad(%{"result" => "error", "error" => "invalid_secret"})

    assert {:cancel, {:frontpad, "invalid_secret"}} = sync(order)
    assert %{status: "failed"} = Repo.reload!(order).crm
    assert %{status: :auth} = Delivest.Integrations.Health.get(:frontpad, order.branch_id)

    stub_frontpad(%{"result" => "success", "order_id" => "901"})
    assert {:cancel, :order_not_pending} = sync(order)
    assert %{status: :auth} = Delivest.Integrations.Health.get(:frontpad, order.branch_id)
  end

  test "permanent crm errors stop retries" do
    {:ok, order} = place_order(branch(frontpad(true)), external_id: nil)

    assert {:cancel, {:missing_external_id, _}} = sync(order)
    assert %{status: "failed"} = Repo.reload!(order).crm
  end

  describe "status webhook" do
    alias Delivest.Integrations.Frontpad.Webhook
    alias Delivest.Oms.{OrderFlow, Orders, OrderTransition}

    defp sent_order(branch) do
      {:ok, order} = place_order(branch)
      stub_frontpad(%{"result" => "success", "order_id" => "900"})
      :ok = sync(order)
      Repo.reload!(order)
    end

    test "maps the crm status code to the order status" do
      branch = branch(frontpad(true))
      order = sent_order(branch)

      assert {:ok, updated} =
               Webhook.change_status("token-#{branch.id}", 900, 4, "2026-10-20 12:03:00")

      assert updated.status == :ready
      assert updated.crm.remote_status_code == "4"
      assert updated.crm.remote_status_at == ~U[2026-10-20 09:03:00Z]

      assert [%Event{}] =
               Repo.all(from(e in Event, where: e.action == "order.crm_status_changed"))

      assert order.status == :accepted

      assert [
               {:created, :accepted, :crm},
               {:accepted, :preparing, :crm},
               {:preparing, :ready, :crm}
             ] =
               Repo.all(
                 from(t in OrderTransition,
                   where: t.order_id == ^order.id,
                   order_by: t.id,
                   select: {t.from, t.to, t.source}
                 )
               )
    end

    test "an order handed to the crm counts as confirmed" do
      branch = branch(frontpad(true))
      {:ok, order} = place_order(branch)
      assert order.status == :created

      stub_frontpad(%{"result" => "success", "order_id" => "900"})
      :ok = sync(order)
      assert Repo.reload!(order).status == :accepted
    end

    test "completed crm orders stop being active" do
      branch = branch(frontpad(true))
      sent_order(branch)

      {:ok, updated} = Webhook.change_status("token-#{branch.id}", "900", "5", nil)
      refute OrderFlow.active?(updated)
      assert updated.status == :completed
    end

    test "a crm cancel cancels the order without an operator alert" do
      branch = branch(frontpad(true))
      order = sent_order(branch)

      {:ok, updated} = Webhook.change_status("token-#{branch.id}", "900", "6", nil)
      assert updated.status == :cancelled
      assert Orders.list_unacknowledged_cancellations(branch.id) == []

      assert [{:accepted, :cancelled, :crm}] =
               Repo.all(
                 from(t in OrderTransition,
                   where: t.order_id == ^order.id and t.to == :cancelled,
                   select: {t.from, t.to, t.source}
                 )
               )
    end

    test "unknown codes keep the previous status" do
      branch = branch(frontpad(true))
      sent_order(branch)

      assert {:ok, updated} = Webhook.change_status("token-#{branch.id}", "900", "99", nil)
      assert updated.status == :accepted
      assert updated.crm.remote_status_code == "99"
    end

    test "crm statuses never move back and unmapped codes keep the status" do
      branch = branch(frontpad(true))
      sent_order(branch)
      token = "token-#{branch.id}"

      {:ok, _} = Webhook.change_status(token, "900", "4", nil)
      {:ok, updated} = Webhook.change_status(token, "900", "2", nil)
      assert updated.status == :ready
      assert updated.crm.remote_status == "delivering"

      {:ok, updated} = Webhook.change_status(token, "900", "99", nil)
      assert updated.status == :ready
    end

    test "a webhook goes through the inbox once and waits for the order" do
      alias Delivest.Integrations.Inbox
      alias Delivest.Integrations.Inbox.{Message, Worker}

      branch = branch(frontpad(true))
      token = "token-#{branch.id}"

      params = %{
        "action" => "change_status",
        "order_id" => "900",
        "status" => "4",
        "datetime" => nil
      }

      assert {:ok, %{result: "success"}} = Webhook.handle(token, params)
      assert {:ok, %{result: "success"}} = Webhook.handle(token, params)
      assert [%Message{status: :pending} = message] = Inbox.list(:frontpad)
      assert message.branch_id == branch.id
      assert_enqueued(worker: Worker, args: %{id: message.id})

      assert {:error, :not_found} = perform_job(Worker, %{id: message.id})
      assert %Message{status: :pending, error: ":not_found"} = Repo.reload!(message)

      order = sent_order(branch)
      assert :ok = perform_job(Worker, %{id: message.id})
      assert %Message{status: :processed, error: nil} = Repo.reload!(message)
      assert Repo.reload!(order).status == :ready

      assert :ok = perform_job(Worker, %{id: message.id})
      assert {:error, :not_found} = Webhook.handle("wrong", params)
    end

    test "equal Frontpad event values from two branches keep separate inbox messages" do
      alias Delivest.Integrations.Inbox
      alias Delivest.Integrations.Inbox.Worker

      first = branch(frontpad(true))
      second = branch(frontpad(true))

      params = %{
        "action" => "change_status",
        "order_id" => "900",
        "status" => "4",
        "datetime" => nil
      }

      for branch <- [first, second, first, second] do
        assert {:ok, %{result: "success"}} = Webhook.handle("token-#{branch.id}", params)
      end

      messages = Inbox.list(:frontpad)
      assert length(messages) == 2
      assert MapSet.new(Enum.map(messages, & &1.branch_id)) == MapSet.new([first.id, second.id])
      assert Enum.all?(messages, &(&1.payload == Map.take(params, ~w(order_id status datetime))))
      for message <- messages, do: assert_enqueued(worker: Worker, args: %{id: message.id})

      legacy = Enum.find(messages, &(&1.event_id == "900:4:"))
      Repo.delete!(legacy)
      assert {:ok, %{result: "success"}} = Webhook.handle("token-#{second.id}", params)
      assert [%{branch_id: second_id}] = Inbox.list(:frontpad)
      assert second_id == second.id
    end

    test "inbox retry diagnostics mask provider details" do
      alias Delivest.Integrations.Inbox

      branch = branch(frontpad(true))
      assert {:ok, :accepted} = Inbox.accept(:frontpad, "private-error", branch.id, %{})
      [message] = Inbox.list(:frontpad)
      assert {:ok, updated} = Inbox.retrying(message, {:http_error, 500, "secret-token"})
      refute updated.error =~ "secret-token"
    end

    test "globally identified provider events cannot cross branches" do
      alias Delivest.Integrations.Inbox

      first = branch(frontpad(true))
      second = branch(frontpad(true))
      assert {:ok, :accepted} = Inbox.accept(:iiko, "same-event", first.id, %{"owner" => "first"})

      assert {:error, :inbox_branch_conflict} =
               Inbox.accept(:iiko, "same-event", second.id, %{"owner" => "second"})

      assert [%{branch_id: first_id, payload: %{"owner" => "first"}}] = Inbox.list(:iiko)
      assert first_id == first.id
    end

    test "a webhook that keeps failing is marked failed on the last attempt" do
      alias Delivest.Integrations.Inbox
      alias Delivest.Integrations.Inbox.{Message, Worker}

      branch = branch(frontpad(true))
      params = %{"action" => "change_status", "order_id" => "901", "status" => "4"}
      {:ok, _reply} = Webhook.handle("token-#{branch.id}", params)
      [message] = Inbox.list(:frontpad)

      assert {:error, :not_found} = perform_job(Worker, %{id: message.id}, attempt: 8)
      assert %Message{status: :failed} = Repo.reload!(message)
    end

    test "a wrong token finds nothing" do
      sent_order(branch(frontpad(true)))
      assert {:error, :not_found} = Webhook.change_status("wrong", "900", "4", nil)
    end

    test "new orders ask Frontpad for the configured status hooks" do
      branch = branch(frontpad(true))
      {:ok, order} = place_order(branch)
      test_pid = self()

      Req.Test.stub(Delivest.HTTP.Client, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:params, URI.decode_query(body)})
        Req.Test.json(conn, %{"result" => "success", "order_id" => "1"})
      end)

      :ok = sync(order)

      assert_receive {:params, params}
      hooks = for {"hook_status[" <> _, code} <- params, do: code
      assert Enum.sort(hooks) == ["2", "4", "5", "6"]
      assert params["hook_url"] =~ "/integrations/crm/frontpad/token-#{branch.id}"
    end
  end
end
