defmodule DelivestWeb.Staff.OrderLive.OrdersTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.OrderFixtures

  alias Delivest.Features.Settings
  alias Delivest.Couriers.Delivery
  alias Delivest.Fiscal.Receipt
  alias Delivest.Identity.Branch.{BranchInfo, CourierSettings}
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Oms.Order
  alias Delivest.Repo

  defp eventually(fun, attempts \\ 120) do
    cond do
      fun.() ->
        true

      attempts == 0 ->
        false

      true ->
        receive do
        after
          25 -> eventually(fun, attempts - 1)
        end
    end
  end

  defp capability_revision(view) do
    [revision] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#shown-order")
      |> LazyHTML.attribute("data-capability-revision")

    String.to_integer(revision)
  end

  test "receipt commands open confirmation only for the required staff permission", %{conn: conn} do
    branch = insert(:branch)
    order = order_fixture(branch.id)

    for {status, event, permission} <- [
          {:fail, "correct_receipt", "admin"},
          {:done, "refund_receipt", "finance.receipts_refund"}
        ] do
      receipt =
        Repo.insert!(%Receipt{
          order_id: order.id,
          branch_id: branch.id,
          kind: :sell,
          provider: "atol",
          amount: 15_000,
          status: status
        })

      for {permissions, permitted?} <- [
            {["orders.read"], false},
            {["orders.read", permission], true}
          ] do
        staff = insert(:staff, role: insert(:role, permissions: permissions))
        insert(:staff_branch, staff: staff, branch: branch)
        session = init_test_session(recycle(conn), %{"staff_id" => staff.id})

        {:ok, view, _html} = live(session, ~p"/staff/b/#{branch}/orders/#{order.id}")
        control = ~s([phx-click="#{event}"][phx-value-id="#{receipt.id}"])

        if permitted? do
          view |> element(control) |> render_click()
          assert has_element?(view, "#order-receipt-confirmation")
          render_click(view, "dismiss_receipt")
        else
          refute has_element?(view, control)
          render_click(view, event, %{"id" => receipt.id})
        end

        refute has_element?(view, "#order-receipt-confirmation")
        assert Repo.reload!(receipt).status == status
      end
    end
  end

  describe "orders management page" do
    test "active queue reads old orders with a stable next cursor", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
      old = ~U[2026-10-19 10:00:00Z]

      orders =
        for _ <- 1..21 do
          branch.id
          |> order_fixture()
          |> Ecto.Changeset.change(inserted_at: old)
          |> Repo.update!()
        end

      newest = Enum.max_by(orders, & &1.id)
      oldest = Enum.min_by(orders, & &1.id)
      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/orders?period=active&page_size=20")

      assert has_element?(view, "#orders-#{newest.id}")
      refute has_element?(view, "#orders-#{oldest.id}")
      view |> element("a", "Next page") |> render_click()
      assert has_element?(view, "#orders-#{oldest.id}")
      refute has_element?(view, "#orders-#{newest.id}")
    end

    test "renders the orders page with filtering controls for the active branch", %{conn: conn} do
      branch = insert(:branch, name: "Delivery Branch")
      admin_role = insert(:role, permissions: ["admin"])
      staff = insert(:staff, role: admin_role)

      conn =
        init_test_session(conn, %{
          "staff_id" => staff.id,
          "active_branch_id" => branch.id
        })

      {:ok, lv, html} = live(conn, ~p"/staff/b/#{branch}/orders")

      assert html =~ "Orders"
      assert has_element?(lv, "#orders-filters #orders-period")
      assert has_element?(lv, "#orders-filters #order-status-tab-created")
      assert has_element?(lv, "#orders-filters #order-status-select")
      assert has_element?(lv, "#orders-filters #orders-fullscreen")
      refute has_element?(lv, "#orders-page #orders-sort-urgency, #orders-page #orders-sort-time")
      assert has_element?(lv, "#orders-filters #intake-menu[aria-controls=intake-dialog]")
      refute has_element?(lv, "#orders-page #receipt-alerts")
      assert has_element?(lv, "#orders.orders-queue-grid")
      refute has_element?(lv, "#orders-page table#orders-table")
      assert html =~ "orders-search"
      assert html =~ "orders-sound-toggle"
    end

    test "refreshes the current list when a new order notification is missed", %{conn: conn} do
      branch = insert(:branch)
      staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/orders?period=all")

      :sys.replace_state(view.pid, fn state ->
        Delivest.Oms.Orders.unsubscribe(branch.id)
        state
      end)

      order = order_fixture(branch.id)
      card = "#orders-#{order.id}"
      refute has_element?(view, card)
      assert has_element?(view, "#orders-empty")

      send(view.pid, :refresh_orders)
      assert has_element?(view, card)
      refute has_element?(view, "#orders-empty")
    end
  end

  test "payment editing in order details follows staff permissions and order locks", %{conn: conn} do
    branch = insert(:branch)
    order = order_fixture(branch.id)

    for {permissions, editable?} <- [
          {["orders.read"], false},
          {["orders.read", "orders.update"], true}
        ] do
      staff = insert(:staff, role: insert(:role, permissions: permissions))
      insert(:staff_branch, staff: staff, branch: branch)

      session =
        init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, view, _} = live(session, ~p"/staff/b/#{branch}/orders/#{order.id}")
      assert has_element?(view, "#shown-order #order-payment-method-#{order.id}") == editable?
    end

    order |> Ecto.Changeset.change(status: :completed) |> Repo.update!()
    admin = insert(:staff, role: insert(:role, permissions: ["admin"]))
    session = init_test_session(conn, %{"staff_id" => admin.id, "active_branch_id" => branch.id})
    {:ok, view, _} = live(session, ~p"/staff/b/#{branch}/orders/#{order.id}")
    refute has_element?(view, "#shown-order #order-payment-method-#{order.id}")
    assert has_element?(view, "#shown-order .order-card-footer", "Cash")
  end

  test "an open CRM order card gains manual controls when its integration turns off", %{
    conn: conn
  } do
    branch = insert(:branch)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{enabled: true, provider: :frontpad}
    })

    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)

    product = insert_branch_product(branch.id, price: 150)
    {:ok, cart} = Delivest.Oms.Carts.create_cart(%{branch_id: branch.id})
    {:ok, _, _} = Delivest.Oms.Carts.add_item(cart.id, product.id, 1)

    {:ok, order} =
      Delivest.Oms.Orders.create_order(%{
        "cart_id" => cart.id,
        "branch_id" => branch.id,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash"
      })

    order =
      order |> Order.crm_changeset(%{provider: "frontpad", status: "pending"}) |> Repo.update!()

    path = ~p"/staff/b/#{branch}/orders/#{order.id}?period=all"
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, lv, _} = live(conn, path)

    assert has_element?(lv, "#order-crm-state-#{order.id}")
    refute has_element?(lv, "#order-payment-#{order.id}")
    refute has_element?(lv, "#order-next-#{order.id}")
    refute has_element?(lv, "#shown-order a[title='Edit Order']")
    assert has_element?(lv, "#order-gateway-#{order.id}")
    initial_revision = capability_revision(lv)

    assert {:ok, preview} = Settings.preview(staff, "integration_frontpad", :franchise)

    assert {:ok, _} =
             Settings.configure(staff, "integration_frontpad", :franchise, false, preview)

    assert eventually(fn -> has_element?(lv, "#order-payment-#{order.id}") end)
    assert has_element?(lv, "#order-next-#{order.id}")
    assert has_element?(lv, "#shown-order a[title='Edit Order']")
    refute has_element?(lv, "#order-crm-state-#{order.id}")
    refute has_element?(lv, "#order-gateway-#{order.id}")
    disabled_revision = capability_revision(lv)
    assert disabled_revision > initial_revision

    assert {:ok, _} = Settings.configure(staff, "integration_frontpad", :franchise, true)
    assert eventually(fn -> has_element?(lv, "#order-crm-state-#{order.id}") end)
    assert has_element?(lv, "#order-gateway-#{order.id}")
    refute has_element?(lv, "#order-payment-#{order.id}")
    refute has_element?(lv, "#order-next-#{order.id}")
    assert capability_revision(lv) > disabled_revision
  end

  test "an open delivery order card refreshes courier controls when the capability changes", %{
    conn: conn
  } do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)

    product = insert_branch_product(branch.id, price: 150)
    {:ok, cart} = Delivest.Oms.Carts.create_cart(%{branch_id: branch.id})
    {:ok, _, _} = Delivest.Oms.Carts.add_item(cart.id, product.id, 1)

    {:ok, order} =
      Delivest.Oms.Orders.create_order(%{
        "cart_id" => cart.id,
        "branch_id" => branch.id,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash"
      })

    order =
      order
      |> Ecto.Changeset.change(fulfillment_type: :delivery, status: :accepted)
      |> Repo.update!()

    assert {:ok, _} = Settings.configure(staff, "couriers", :franchise, true)
    assert {:ok, _} = Settings.configure(staff, "couriers", {:branch, branch.id}, true)

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/orders/#{order.id}?period=all")
    assert has_element?(lv, "#order-find-courier-#{order.id}")
    initial_revision = capability_revision(lv)

    assert {:ok, preview} = Settings.preview(staff, "couriers", {:branch, branch.id})
    assert {:ok, _} = Settings.configure(staff, "couriers", {:branch, branch.id}, false, preview)
    assert eventually(fn -> not has_element?(lv, "#order-find-courier-#{order.id}") end)
    disabled_revision = capability_revision(lv)
    assert disabled_revision > initial_revision

    assert {:ok, _} = Settings.configure(staff, "couriers", {:branch, branch.id}, true)
    assert eventually(fn -> has_element?(lv, "#order-find-courier-#{order.id}") end)
    assert capability_revision(lv) > disabled_revision
  end

  test "an open Yandex courier card hides search when its integration turns off", %{conn: conn} do
    branch = insert(:branch)
    Repo.insert!(%BranchInfo{branch_id: branch.id, couriers: %CourierSettings{source: :yandex}})
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)

    product = insert_branch_product(branch.id, price: 150)
    {:ok, cart} = Delivest.Oms.Carts.create_cart(%{branch_id: branch.id})
    {:ok, _, _} = Delivest.Oms.Carts.add_item(cart.id, product.id, 1)

    {:ok, order} =
      Delivest.Oms.Orders.create_order(%{
        "cart_id" => cart.id,
        "branch_id" => branch.id,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash"
      })

    order =
      order
      |> Ecto.Changeset.change(fulfillment_type: :delivery, status: :accepted)
      |> Repo.update!()

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/orders/#{order.id}?period=all")
    assert has_element?(lv, "#order-find-courier-#{order.id}")
    assert has_element?(lv, "#order-estimate-delivery-#{order.id}")

    assert {:ok, preview} = Settings.preview(staff, "integration_yandex_delivery", :franchise)

    assert {:ok, _} =
             Settings.configure(staff, "integration_yandex_delivery", :franchise, false, preview)

    assert eventually(fn -> not has_element?(lv, "#order-find-courier-#{order.id}") end)
    refute has_element?(lv, "#order-estimate-delivery-#{order.id}")

    assert {:ok, _} = Settings.configure(staff, "integration_yandex_delivery", :franchise, true)
    assert eventually(fn -> has_element?(lv, "#order-find-courier-#{order.id}") end)
    assert has_element?(lv, "#order-estimate-delivery-#{order.id}")
  end

  describe "order actions" do
    setup %{conn: conn} do
      branch = insert(:branch)
      order = create_order(branch.id)

      %{conn: conn, branch: branch, order: order}
    end

    defp create_order(branch_id) do
      product = insert_branch_product(branch_id, price: 150)

      {:ok, cart} =
        Delivest.Oms.Carts.create_cart(%{
          session_id: "lv-#{System.unique_integer([:positive])}",
          branch_id: branch_id
        })

      {:ok, _, _} = Delivest.Oms.Carts.add_item(cart.id, product.id, 1)

      {:ok, order} =
        Delivest.Oms.Orders.create_order(%{
          "cart_id" => cart.id,
          "branch_id" => branch_id,
          "fulfillment_type" => "pickup",
          "payment_method" => "cash"
        })

      order
    end

    defp login(conn, permissions, branch) do
      staff = insert(:staff, role: insert(:role, permissions: permissions))
      insert(:staff_branch, staff: staff, branch: branch)

      init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    end

    test "receiving, payment and source filters are URL backed", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, lv, _html} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders?period=all")

      assert has_element?(lv, "#orders-#{order.id}")

      lv
      |> form("#orders-filter-form", %{"period" => "all", "receiving" => "delivery"})
      |> render_change()

      assert_patch(lv)
      refute has_element?(lv, "#orders-#{order.id}")

      {:ok, filtered, _html} =
        live(
          login(conn, ["admin"], branch),
          ~p"/staff/b/#{branch}/orders?period=all&receiving=pickup&payment=cash&source=app"
        )

      assert has_element?(filtered, "#orders-#{order.id}")
      assert has_element?(filtered, "#orders-receiving option[value='pickup'][selected]")
      assert has_element?(filtered, "#orders-payment option[value='cash'][selected]")
      assert has_element?(filtered, "#orders-source option[value='app'][selected]")
    end

    test "staff cannot jump over a step", %{conn: conn, branch: branch, order: order} do
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      refute has_element?(lv, ~s{select[name="status"]})

      html = render_click(lv, "advance", %{"order-id" => order.id, "to" => "ready"})

      assert html =~ "The order status has already changed"
      assert Delivest.Repo.reload!(order).status == :created
    end

    test "revoked order permission blocks action in an open queue", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      role = insert(:role, permissions: ["orders.read", "orders.update"])
      staff = insert(:staff, role: role)
      insert(:staff_branch, staff: staff, branch: branch)
      conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/orders")
      role |> Ecto.Changeset.change(permissions: ["orders.read"]) |> Delivest.Repo.update!()

      render_click(lv, "advance", %{"order-id" => order.id, "to" => "accepted"})
      assert Delivest.Repo.reload!(order).status == :created
    end

    test "the cook moves only kitchen steps", %{conn: conn, branch: branch, order: order} do
      conn = login(conn, ["orders.read", "orders.cook"], branch)
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/orders")

      refute has_element?(lv, "#order-next-#{order.id}")
      refute has_element?(lv, "#order-cancel-#{order.id}")

      {:ok, _} = Delivest.Oms.Orders.advance_order(order, :accepted, :system)

      lv |> element("#order-next-#{order.id}") |> render_click()
      lv |> element("#order-next-#{order.id}") |> render_click()
      assert Delivest.Repo.reload!(order).status == :ready
      refute has_element?(lv, "#order-next-#{order.id}")

      assert [_, %{source: :staff, staff_id: staff_id}, %{to: :ready}] =
               Delivest.Repo.preload(Delivest.Repo.reload!(order), :transitions).transitions

      assert has_element?(lv, "#order-history-#{order.id}")
      assert staff_id
    end

    test "an admin reverts the last step with a reason", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, _} = Delivest.Oms.Orders.advance_order(order, :ready, :system)
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      lv |> element("#order-revert-#{order.id}") |> render_click()
      assert has_element?(lv, "#revert-status-form")

      lv |> form("#revert-status-form", revert: %{reason: "  "}) |> render_submit()
      assert Delivest.Repo.reload!(order).status == :ready

      lv |> element("#order-revert-#{order.id}") |> render_click()
      lv |> form("#revert-status-form", revert: %{reason: "Нажали по ошибке"}) |> render_submit()

      assert Delivest.Repo.reload!(order).status == :preparing
      assert has_element?(lv, "#order-history-#{order.id} .line-through")
    end

    test "an open revert prompt cannot revert a newer transition", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, accepted} = Delivest.Oms.Orders.advance_order(order, :accepted, :system)
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      lv |> element("#order-revert-#{order.id}") |> render_click()
      assert has_element?(lv, "#revert-status-modal[role=alertdialog]")

      {:ok, _ready} = Delivest.Oms.Orders.advance_order(accepted, :ready, :system)

      lv
      |> form("#revert-status-form", revert: %{reason: "Устаревшее подтверждение"})
      |> render_submit()

      assert Repo.reload!(order).status == :ready
      assert has_element?(lv, "#revert-status-modal [role=alert]")
    end

    test "operators without the revert right see no revert", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, _} = Delivest.Oms.Orders.advance_order(order, :accepted, :system)
      conn = login(conn, ["orders.read", "orders.update"], branch)
      {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/orders")

      assert has_element?(lv, "#order-next-#{order.id}")
      refute has_element?(lv, "#order-revert-#{order.id}")
    end

    test "the next step button walks the order to completion", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      for status <- [:accepted, :preparing, :ready, :completed] do
        lv |> element("#order-next-#{order.id}") |> render_click()
        assert Delivest.Repo.reload!(order).status == status
      end

      refute has_element?(lv, "#order-next-#{order.id}")
    end

    test "the restaurant can hand off and complete its own delivery without a claim", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      order
      |> Ecto.Changeset.change(fulfillment_type: :delivery, status: :ready)
      |> Repo.update!()

      {:ok, lv, _} =
        live(
          login(conn, ["orders.read", "orders.update"], branch),
          ~p"/staff/b/#{branch}/orders/#{order.id}"
        )

      for status <- [:delivering, :completed] do
        refute has_element?(lv, "#order-manual-delivery-#{order.id}")
        lv |> element("#order-next-#{order.id}") |> render_click()
        assert Repo.reload!(order).status == status
      end
    end

    test "an operator confirms both delivery steps while the Yandex claim remains separate", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      order
      |> Ecto.Changeset.change(fulfillment_type: :delivery, status: :ready)
      |> Repo.update!()

      delivery =
        Repo.insert!(%Delivery{
          branch_id: branch.id,
          order_id: order.id,
          provider: :yandex,
          external_id: "claim-id",
          status: :assigned,
          details: %{"status" => "performer_found"}
        })

      {:ok, lv, _} =
        live(
          login(conn, ["orders.read", "orders.update"], branch),
          ~p"/staff/b/#{branch}/orders/#{order.id}"
        )

      form_id = "#order-manual-delivery-#{order.id}"
      claim_id = "#order-yandex-claim-state-#{order.id}"
      refute has_element?(lv, "#order-next-#{order.id}")
      assert has_element?(lv, claim_id, "Courier assigned")

      assert lv |> form(form_id, reason: "  ") |> render_submit() =~ "Enter a reason"
      assert Repo.reload!(order).status == :ready

      lv |> form(form_id, reason: "  Called the courier  ") |> render_submit()
      assert Repo.reload!(order).status == :delivering
      assert has_element?(lv, claim_id, "Courier assigned")

      lv |> form(form_id, reason: "Customer confirmed") |> render_submit()
      assert Repo.reload!(order).status == :completed
      refute has_element?(lv, form_id)
      assert has_element?(lv, claim_id, "Courier assigned")

      assert [
               %{
                 to: :delivering,
                 source: :staff,
                 staff_id: author,
                 reason: "Called the courier",
                 inserted_at: %DateTime{}
               },
               %{
                 to: :completed,
                 source: :staff,
                 staff_id: author,
                 reason: "Customer confirmed",
                 inserted_at: %DateTime{}
               }
             ] = Repo.preload(Repo.reload!(order), :transitions).transitions

      assert is_binary(author)
      assert has_element?(lv, "#order-history-#{order.id}", "Customer confirmed")

      assert {:ok, _} =
               Delivest.Couriers.report(delivery, :picked_up, %{"status" => "pickuped"})

      assert eventually(fn -> has_element?(lv, claim_id, "Courier is on the way") end)
      assert Repo.reload!(order).status == :completed
    end

    test "an order opens in the side panel", %{conn: conn, branch: branch, order: order} do
      {:ok, lv, _html} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders/#{order.id}")

      assert has_element?(lv, "#order-slideover-sheet[data-open=true]")
      assert has_element?(lv, "#shown-order #order-next-#{order.id}")
      refute has_element?(lv, "#orders-#{order.id}")

      lv |> element("#order-next-#{order.id}") |> render_click()
      assert Delivest.Repo.reload!(order).status == :accepted
    end

    test "staff can distinguish storefront platforms and identify the checkout operation", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      key = Ecto.UUID.generate()

      order
      |> Ecto.Changeset.change(
        checkout_platform: :android,
        idempotency_key: key,
        idempotency_owner: "fixture",
        idempotency_fingerprint: "fixture"
      )
      |> Repo.update!()

      web_order =
        branch.id
        |> order_fixture()
        |> Ecto.Changeset.change(checkout_platform: :web)
        |> Repo.update!()

      signed_in = login(conn, ["admin"], branch)

      {:ok, view, _} =
        live(put_session(signed_in, "locale", "ru"), ~p"/staff/b/#{branch}/orders")

      assert has_element?(view, "#order-source-#{order.id}", "Android")
      assert has_element?(view, "#order-source-#{web_order.id}", "Веб")
      refute has_element?(view, "#order-operation-#{order.id}")

      view |> element("#order-view-#{order.id}") |> render_click()
      assert has_element?(view, "#shown-order #order-operation-#{order.id}", key)

      for {locale, label} <- [{"ru", "Веб"}, {"en", "Web"}] do
        {:ok, localized, _} =
          live(put_session(signed_in, "locale", locale), ~p"/staff/b/#{branch}/orders")

        assert has_element?(localized, "#order-source-#{web_order.id}", label)
        localized |> element("#order-view-#{web_order.id}") |> render_click()
        assert has_element?(localized, "#shown-order #order-source-#{web_order.id}", label)
      end
    end

    test "created queue cards expose status and actions in the footer", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, view, _} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders?period=all")

      footer = "#orders-#{order.id} .orders-card-footer"
      assert has_element?(view, "#{footer} #order-status-#{order.id}")
      assert has_element?(view, "#{footer} #order-next-#{order.id}")
      assert has_element?(view, "#{footer} #order-open-#{order.id}[data-order-open]")

      assert has_element?(
               view,
               "#order-history-#{order.id} .orders-card-history-created",
               "Создан"
             )
    end

    test "delivery queue cards use the customer promise in the branch timezone", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      Repo.insert!(%BranchInfo{branch_id: branch.id, timezone: "Asia/Yekaterinburg"})
      Cachex.del(:branch_cache, {:timezone, branch.id})

      order
      |> Ecto.Changeset.change(
        fulfillment_type: :delivery,
        cook_by: ~U[2026-12-03 11:15:00Z],
        promised_delivery_at: ~U[2026-12-03 12:45:00Z],
        status: :accepted
      )
      |> Repo.update!()

      {:ok, view, _} =
        live(login(conn, ["orders.read"], branch), ~p"/staff/b/#{branch}/orders?period=all")

      assert has_element?(view, "#orders-#{order.id} .orders-card-deadline", "17:45")
      refute has_element?(view, "#orders-#{order.id} .orders-card-deadline", "16:15")
      assert has_element?(view, "#order-clock-#{order.id}[data-at='2026-12-03T12:45:00Z']")
    end

    test "kitchen late orders render in a header disclosure with branch-local deadlines", %{
      branch: branch,
      order: order
    } do
      branch = %{branch | info: %BranchInfo{timezone: "Asia/Yekaterinburg"}}
      order = %{order | cook_by: ~U[2026-12-03 11:15:00Z]}

      html =
        render_component(&DelivestWeb.StaffHeader.staff_header/1,
          current_path: "/staff/b/#{branch.id}/orders",
          current_branch: branch,
          kitchen_late_orders: [order]
        )

      assert html =~ ~s(id="kitchen-late-disclosure")
      assert html =~ ~s(id="kitchen-late-trigger")
      assert html =~ ~s(aria-controls="kitchen-late-orders")
      assert html =~ ~s(id="kitchen-late-#{order.id}")
      assert html =~ ~s(href="#{~p"/staff/b/#{branch}/orders/#{order.id}"}")
      assert html =~ "16:15"
      refute html =~ "fixed inset-x-4 bottom-4"
    end

    test "queue cards show branch-local times, meaningful sources and permission-aware actions",
         %{
           conn: conn,
           branch: branch,
           order: order
         } do
      Repo.insert!(%BranchInfo{branch_id: branch.id, timezone: "Asia/Yekaterinburg"})
      Cachex.del(:branch_cache, {:timezone, branch.id})

      order =
        order
        |> Ecto.Changeset.change(
          source: "local_admin_operations_demo",
          inserted_at: ~U[2026-12-03 10:00:00Z],
          cook_by: ~U[2026-12-03 11:15:00Z]
        )
        |> Repo.update!()

      {:ok, _} = Delivest.Oms.Orders.advance_order(order, :accepted, :system)
      order = Delivest.Oms.Orders.get_order(order.id)
      transition = List.last(order.transitions)

      transition
      |> Ecto.Changeset.change(inserted_at: ~U[2026-12-03 10:30:00.000000Z])
      |> Repo.update!()

      {:ok, view, _} =
        live(login(conn, ["orders.read"], branch), ~p"/staff/b/#{branch}/orders?period=all")

      card = "#orders-#{order.id}"
      assert has_element?(view, "article#{card}[data-status=accepted]")
      refute has_element?(view, "#orders-list table")
      assert has_element?(view, "#{card} .orders-card-meta", "Создан")
      assert has_element?(view, "#{card} .orders-card-meta", "15:00")
      assert has_element?(view, "#{card} .orders-card-deadline", "16:15")
      assert has_element?(view, "#{card} .orders-card-history", "15:30")
      refute has_element?(view, "#{card} #order-source-#{order.id}")
      refute has_element?(view, "#{card} [phx-click=delete_click]")
      refute has_element?(view, "#{card} #order-next-#{order.id}")

      view |> element("#order-open-#{order.id}[data-order-open]") |> render_click()
      assert has_element?(view, "#shown-order")
      refute has_element?(view, card)
      refute has_element?(view, "#orders-empty")
      assert has_element?(view, "#shown-order #order-history-#{order.id}", "15:30")
      refute has_element?(view, "#shown-order [phx-click=delete_click]")
    end

    test "historic CRM silence and automatic cancellation notes are absent without hiding real notes",
         %{
           conn: conn,
           branch: branch,
           order: order
         } do
      legacy =
        "Frontpad has not changed the status of order #{order.number} for a long time. Check the order in Frontpad"

      {:ok, order} =
        Delivest.Oms.Orders.update_order_crm(order, %{
          provider: "frontpad",
          status: "sent",
          alert: legacy
        })

      conn = login(conn, ["admin"], branch) |> Plug.Conn.put_session(:locale, "ru")
      {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/orders?period=all")
      refute render(view) =~ legacy
      view |> element("#order-open-#{order.id}") |> render_click()
      refute has_element?(view, "#shown-order #order-crm-alert-#{order.id}")

      for note <- ["Cancelled in CRM", "Отменён в CRM"] do
        order =
          order
          |> Ecto.Changeset.change(status: :cancelled, cancel_reason: :other, cancel_note: note)
          |> Repo.update!()

        {:ok, cancelled, _} = live(conn, ~p"/staff/b/#{branch}/orders/#{order.id}?period=all")
        refute has_element?(cancelled, "#order-cancel-reason-#{order.id}")
        refute render(cancelled) =~ note
      end

      order
      |> Ecto.Changeset.change(
        status: :cancelled,
        cancel_reason: :other,
        cancel_note: "Клиент перенёс заказ"
      )
      |> Repo.update!()

      {:ok, genuine, _} = live(conn, ~p"/staff/b/#{branch}/orders/#{order.id}?period=all")
      assert has_element?(genuine, "#order-cancel-reason-#{order.id}", "Клиент перенёс заказ")
    end

    test "the card expands all products and opens the complete order with the same filters", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      for index <- 2..10 do
        product = insert_branch_product(branch.id, price: 100)

        item =
          Delivest.Repo.insert!(%Delivest.Oms.OrderItem{
            order_id: order.id,
            product_id: product.id,
            title: "Item #{index}",
            quantity: 1,
            price: 100
          })

        Delivest.Repo.insert!(%Delivest.Oms.OrderItemModifier{
          order_item_id: item.id,
          name: "Modifier #{index}",
          quantity: 1,
          price: 0
        })
      end

      {:ok, _order} = Delivest.Oms.Orders.advance_order(order, :accepted, :system)

      {:ok, lv, _html} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders?period=all")

      card = "#orders-#{order.id}"
      refute has_element?(lv, "#{card} #order-payments-#{order.id}")
      refute has_element?(lv, "#{card} #order-history-#{order.id}", "System")
      assert has_element?(lv, "#{card} .order-card-number", "##{order.daily_number}")
      assert has_element?(lv, "#{card} .order-card-number[title='#{order.number}']")

      assert has_element?(
               lv,
               "#{card} details.orders-card-products:not([open]) summary",
               "Состав · 10"
             )

      assert has_element?(lv, "#{card} .orders-card-product-list li:nth-child(10)")
      assert has_element?(lv, "#{card} .orders-card-product-list li", "Item 10")
      assert has_element?(lv, "#{card} .orders-card-product-list", "Modifier 10")

      lv |> element("#order-view-#{order.id}") |> render_click()
      assert_patch(lv, ~p"/staff/b/#{branch}/orders/#{order.id}?period=all")
      assert has_element?(lv, "#shown-order .order-detail-items tbody tr:nth-child(10)")
      assert has_element?(lv, "#shown-order .order-detail-items", "Modifier 10")
      refute has_element?(lv, "#shown-order .order-card-number")
      assert has_element?(lv, "#shown-order #order-payments-#{order.id}")
      assert has_element?(lv, "#shown-order #order-history-#{order.id}", "System")
    end

    test "the customer modal follows the employee's profile and branch permissions", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      client =
        insert(:client,
          name: "Known customer",
          phone: "+79995551234",
          operator_note: "Profile note"
        )

      order = with_customer(order, client_id: client.id, customer_phone: client.phone)
      another = create_order(branch.id) |> with_customer(client_id: client.id)
      foreign = create_order(insert(:branch).id) |> with_customer(client_id: client.id)

      {:ok, lv, _html} =
        live(
          login(conn, ["orders.read", "clients.read"], branch),
          ~p"/staff/b/#{branch}/orders?period=all"
        )

      assert has_element?(lv, "#order-customer-#{order.id}", "+7 (999) 555-12-34")
      refute has_element?(lv, "#orders-#{order.id} a[href^='tel:']")

      lv |> element("#order-customer-#{order.id}") |> render_click()
      assert has_element?(lv, "#order-customer-modal[role=dialog]", "Known customer")
      assert has_element?(lv, "#order-customer-modal", "Profile note")
      assert has_element?(lv, "#customer-history-order-#{another.id}")
      refute has_element?(lv, "#customer-history-order-#{foreign.id}")

      lv |> element("#customer-history-order-#{another.id} a") |> render_click()
      assert_patch(lv, ~p"/staff/b/#{branch}/orders/#{another.id}?period=all")
      refute has_element?(lv, "#order-customer-modal")

      render_click(lv, "show_customer", %{"id" => foreign.id})
      refute has_element?(lv, "#order-customer-modal")

      {:ok, limited, _html} =
        live(login(conn, ["orders.read"], branch), ~p"/staff/b/#{branch}/orders")

      limited |> element("#order-customer-#{order.id}") |> render_click()
      assert has_element?(limited, "#customer-history-order-#{order.id}")
      refute has_element?(limited, "#customer-history-order-#{another.id}")
      refute has_element?(limited, "#order-customer-modal", "Profile note")
    end

    test "guest history matches phone and extension within one branch", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      phone = "+79995551234"
      linked = insert(:client, phone: phone, operator_note: "Hidden client note")

      guest =
        with_customer(order,
          client_id: linked.id,
          guest_session_access: true,
          customer_phone: phone,
          customer_phone_ext: "22"
        )

      same_guest =
        create_order(branch.id) |> with_customer(customer_phone: phone, customer_phone_ext: "22")

      other_extension =
        create_order(branch.id) |> with_customer(customer_phone: phone, customer_phone_ext: "23")

      registered =
        create_order(branch.id)
        |> with_customer(client_id: linked.id, customer_phone: phone, customer_phone_ext: "22")

      foreign =
        create_order(insert(:branch).id)
        |> with_customer(customer_phone: phone, customer_phone_ext: "22")

      {:ok, lv, _html} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders?period=all")

      lv |> element("#order-customer-#{guest.id}") |> render_click()
      assert has_element?(lv, "#order-customer-modal", "+7 (999) 555-12-34")
      assert has_element?(lv, "#customer-history-order-#{same_guest.id}")
      refute has_element?(lv, "#customer-history-order-#{other_extension.id}")
      refute has_element?(lv, "#customer-history-order-#{registered.id}")
      refute has_element?(lv, "#customer-history-order-#{foreign.id}")
      refute has_element?(lv, "#order-customer-modal", "Hidden client note")

      lv |> element("#order-customer-close") |> render_click()
      refute has_element?(lv, "#order-customer-modal")
    end

    defp with_customer(order, attrs) do
      order |> Ecto.Changeset.change(attrs) |> Delivest.Repo.update!()
    end

    test "a missing order goes back to the list", %{conn: conn, branch: branch} do
      conn = login(conn, ["admin"], branch)

      assert {:error, {:live_redirect, %{to: path}}} =
               live(conn, ~p"/staff/b/#{branch}/orders/#{Ecto.UUID.generate()}")

      assert path == ~p"/staff/b/#{branch}/orders"
    end

    test "tabs count orders and filter by status", %{conn: conn, branch: branch, order: order} do
      create_order(branch.id)
      |> Ecto.Changeset.change(status: :preparing)
      |> Delivest.Repo.update!()

      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      assert has_element?(
               lv,
               "main #orders-page #orders-filters #order-status-tabs #order-status-tab-created"
             )

      assert has_element?(
               lv,
               "main #orders-page #orders-filters #order-status-tabs #order-status-tab-preparing"
             )

      render_patch(lv, ~p"/staff/b/#{branch}/orders?status=preparing")

      assert has_element?(
               lv,
               "#order-status-select",
               DelivestWeb.Staff.OrderLive.OrderHelpers.status_label(:preparing)
             )

      refute has_element?(lv, "#orders-#{order.id}")
      assert_patch(lv, ~p"/staff/b/#{branch}/orders?status=preparing")
    end

    test "cancelling asks for a reason", %{conn: conn, branch: branch, order: order} do
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      lv |> element("#order-cancel-#{order.id}") |> render_click()

      assert Delivest.Repo.reload!(order).status == :created
      assert has_element?(lv, "#cancel-order-form")

      lv
      |> form("#cancel-order-form", cancel: %{reason: "unreachable", note: "Не берёт трубку"})
      |> render_submit()

      assert %{status: :cancelled, cancel_reason: :unreachable} = Delivest.Repo.reload!(order)
      assert has_element?(lv, "#order-cancel-reason-#{order.id}", "Не берёт трубку")
    end

    test "an unmapped Frontpad status code is shown", %{conn: conn, branch: branch, order: order} do
      {:ok, _order} =
        Delivest.Oms.Orders.update_order_crm(order, %{
          provider: "frontpad",
          status: "sent",
          remote_status_code: "4"
        })

      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      assert has_element?(lv, "#order-unmapped-#{order.id}", "4")
      assert has_element?(lv, "#order-gateway-#{order.id}", "Frontpad")
      refute has_element?(lv, "#order-payment-#{order.id}")
    end

    test "Frontpad resend requires CRM reconciliation confirmation", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      Delivest.Repo.insert!(%Delivest.Identity.Branch.BranchInfo{
        branch_id: branch.id,
        crm: %Delivest.Integrations.Crm.BranchSettings{
          enabled: true,
          provider: :frontpad,
          frontpad: %Delivest.Integrations.Frontpad.Settings{api_key: "key"}
        }
      })

      {:ok, _order} =
        Delivest.Oms.Orders.update_order_crm(order, %{
          provider: "frontpad",
          status: "unknown",
          alert: "Check in Frontpad"
        })

      {:ok, lv, _html} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders/#{order.id}")

      assert has_element?(lv, "#order-crm-resend-form-#{order.id} input[name=confirmed]")

      render_hook(lv, "crm_alert", %{"id" => order.id, "action" => "resend"})
      assert Delivest.Repo.reload!(order).crm.status == "unknown"

      lv
      |> form("#order-crm-resend-form-#{order.id}", %{confirmed: "true"})
      |> render_submit()

      assert Delivest.Repo.reload!(order).crm.status == "pending"
    end

    test "a failed unsent CRM order offers retry even without an alert", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, _} =
        Delivest.Oms.Orders.update_order_crm(order, %{
          provider: "frontpad",
          status: "failed",
          last_error: "request rejected",
          alert: nil
        })

      {:ok, lv, _} =
        live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders/#{order.id}")

      assert has_element?(lv, "#order-crm-retry-unsent-#{order.id}")
    end

    test "an open order shows the closed shift, actual retry time, and clears it after success",
         %{
           conn: conn,
           branch: branch,
           order: order
         } do
      conn = login(conn, ["admin"], branch) |> Plug.Conn.put_session(:locale, "ru")
      {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/orders/#{order.id}")
      assert has_element?(lv, "#shown-order")
      branch_name = branch.name

      {:ok, updated} =
        Delivest.Oms.Orders.update_order_crm(order, %{
          provider: "frontpad",
          status: "pending",
          last_error: ~s({:frontpad, "cash_close"}),
          alert: nil
        })

      assert has_element?(
               lv,
               "#order-crm-alert-#{order.id}",
               "Frontpad отклонил заказ: кассовая смена закрыта. Откройте смену в разделе „Касса“ для филиала „#{branch_name}“"
             )

      refute has_element?(lv, "#order-crm-retry-at-#{order.id}")

      at = DateTime.add(DateTime.utc_now(), 600, :second)

      job =
        Oban.insert!(
          Delivest.Integrations.Crm.SyncWorker.new(
            %{"order_id" => order.id, "branch_id" => branch.id},
            scheduled_at: at
          )
        )

      assert eventually(fn -> has_element?(lv, "#order-crm-retry-at-#{order.id}") end)
      assert has_element?(lv, "#order-crm-retry-at-#{order.id}", "Europe/Moscow")

      assert has_element?(
               lv,
               "#order-crm-retry-at-#{order.id}",
               at |> Delivest.LocalTime.local(branch.id) |> Calendar.strftime("%d.%m %H:%M")
             )

      later = DateTime.add(at, 600, :second)
      job |> Ecto.Changeset.change(scheduled_at: later) |> Delivest.Repo.update!()

      {:ok, updated} =
        Delivest.Oms.Orders.update_order_crm(updated, %{
          attempts: 2,
          cash_close_attempts: 2,
          last_error: ~s({:frontpad, "cash_close"})
        })

      assert has_element?(
               lv,
               "#order-crm-retry-at-#{order.id}",
               later |> Delivest.LocalTime.local(branch.id) |> Calendar.strftime("%d.%m %H:%M")
             )

      {:ok, updated} =
        Delivest.Oms.Orders.update_order_crm(updated, %{
          status: "failed",
          cash_close_attempts: 7
        })

      assert has_element?(
               lv,
               "#order-crm-alert-#{order.id}",
               "Автоматические попытки отправки в Frontpad завершились."
             )

      refute has_element?(lv, "#order-crm-retry-at-#{order.id}")

      {:ok, _} =
        Delivest.Oms.Orders.update_order_crm(updated, %{
          status: "sent",
          external_id: "901",
          external_number: "17",
          last_error: nil,
          alert: nil
        })

      refute has_element?(lv, "#order-crm-alert-#{order.id}")
      assert has_element?(lv, "#shown-order", "#17")
    end

    test "an order of our own carries no gateway note", %{
      conn: conn,
      branch: branch,
      order: order
    } do
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      refute has_element?(lv, "#order-gateway-#{order.id}")
    end

    test "read-only staff cannot change orders", %{conn: conn, branch: branch, order: order} do
      {:ok, lv, _html} = live(login(conn, ["orders.read"], branch), ~p"/staff/b/#{branch}/orders")

      refute has_element?(lv, "#order-next-#{order.id}")
      refute has_element?(lv, "#order-cancel-#{order.id}")

      html = render_click(lv, "advance", %{"order-id" => order.id, "to" => "accepted"})

      assert html =~ "Permission denied"
      assert Delivest.Repo.reload!(order).status == :created
    end

    test "orders of other branches do not appear live", %{conn: conn, branch: branch} do
      {:ok, lv, _html} = live(login(conn, ["admin"], branch), ~p"/staff/b/#{branch}/orders")

      other_branch = insert(:branch)
      foreign_order = create_order(other_branch.id)

      refute has_element?(lv, "#orders-#{foreign_order.id}")

      own_order = create_order(branch.id)
      assert has_element?(lv, "#orders-#{own_order.id}")
    end

    test "orders are split into pages", %{conn: conn, branch: branch, order: first} do
      first
      |> Ecto.Changeset.change(inserted_at: DateTime.add(first.inserted_at, -60))
      |> Delivest.Repo.update!()

      second = create_order(branch.id)
      for _ <- 1..19, do: create_order(branch.id)
      conn = login(conn, ["admin"], branch)

      assert {:error, {:live_redirect, %{to: canonical}}} =
               live(conn, ~p"/staff/b/#{branch}/orders?period=all&page_size=25&sort=time")

      assert URI.decode_query(URI.parse(canonical).query) == %{
               "period" => "all",
               "page_size" => "20",
               "sort" => "time"
             }

      {:ok, lv, _html} = live(conn, canonical)
      assert has_element?(lv, "#orders-#{second.id}")
      refute has_element?(lv, "#orders-#{first.id}")

      {:ok, lv, _html} =
        live(conn, ~p"/staff/b/#{branch}/orders?period=all&page_size=20&page=2&sort=time")

      assert has_element?(lv, "#orders-#{first.id}")
      refute has_element?(lv, "#orders-#{second.id}")

      assert {:error, {:live_redirect, %{to: last_page}}} =
               live(conn, ~p"/staff/b/#{branch}/orders?period=all&page_size=20&page=99&sort=time")

      assert URI.decode_query(URI.parse(last_page).query)["page"] == "2"

      assert {:error, {:live_redirect, %{to: first_page}}} =
               live(conn, ~p"/staff/b/#{branch}/orders?period=all&page_size=20&page=0&sort=time")

      assert URI.decode_query(URI.parse(first_page).query)["page"] == "1"

      {:ok, lv, _html} =
        live(conn, ~p"/staff/b/#{branch}/orders?period=all&page_size=20&sort=time")

      assert has_element?(lv, "#orders-#{second.id}")
    end

    test "orders of another branch cannot be edited", %{conn: conn, branch: branch} do
      other_order = create_order(insert(:branch).id)

      orders = ~p"/staff/b/#{branch}/orders"

      assert {:error, {:redirect, %{to: ^orders}}} =
               live(
                 login(conn, ["admin"], branch),
                 ~p"/staff/b/#{branch}/orders/#{other_order.id}/edit"
               )
    end
  end
end
