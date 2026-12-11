defmodule DelivestWeb.Staff.IntegrationLive.YandexEdaTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.YandexEdaFixtures

  alias Delivest.Integrations.Channels.Products
  alias Delivest.Integrations.YandexEda

  defp sign_in(conn, branch, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: staff, branch: branch)
    init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
  end

  test "an admin generates shared access without a branch and sets up the branch", %{conn: conn} do
    branch = yandex_branch(enabled: false)
    conn = sign_in(conn, branch, ["admin", "integrations.read", "integrations.update"])

    {:ok, lv, _html} =
      live(conn, ~p"/staff/integrations/yandex-eda")

    refute has_element?(lv, "#yandex-eda-client-id")
    assert has_element?(lv, "#yandex-eda-health-summary-capabilities li", "Promotions")
    lv |> element("#yandex-eda-rotate") |> render_click()
    assert has_element?(lv, "#yandex-eda-client-id", YandexEda.get_settings().client_id)

    lv
    |> form("#yandex-eda-shared", yandex_eda_shared: %{partner_name: "Delivest"})
    |> render_submit()

    assert YandexEda.get_settings().partner_name == "Delivest"

    {:ok, lv, _html} = live(conn, ~p"/staff/b/#{branch}/integrations/yandex-eda")
    assert has_element?(lv, "a[href='/staff/integrations/yandex-eda']")

    lv
    |> form("#yandex-eda-branch",
      yandex_eda: %{enabled: "true", accept_mode: "manual", markup_percent: "15", vat: "22"}
    )
    |> render_submit()

    assert %{enabled: true, accept_mode: :manual, markup_percent: 15, vat: 22} =
             YandexEda.get_branch_settings(branch.id)
  end

  test "cancelling credential rotation preserves access for every branch", %{conn: conn} do
    settings = push_credentials()
    branch = yandex_branch()
    conn = sign_in(conn, branch, ["admin"])

    {:ok, lv, html} = live(conn, ~p"/staff/integrations/yandex-eda")
    refute html =~ settings.push_client_secret

    lv |> element("#yandex-eda-rotate") |> render_click()
    assert has_element?(lv, "#yandex-eda-rotation-dialog[role=alertdialog]")
    assert YandexEda.get_settings().client_secret == settings.client_secret

    lv |> element("#yandex-eda-rotation-dialog [data-staff-dialog-cancel]") |> render_click()
    refute has_element?(lv, "#yandex-eda-rotation-dialog")
    assert YandexEda.get_settings().client_secret == settings.client_secret

    lv |> element("#yandex-eda-rotate") |> render_click()
    lv |> form("#yandex-eda-rotation-confirm") |> render_submit()
    refute has_element?(lv, "#yandex-eda-rotation-dialog")
    refute YandexEda.get_settings().client_secret == settings.client_secret
  end

  test "products are switched off for the channel", %{conn: conn} do
    branch = yandex_branch()
    product = menu_product(branch, menu_category(branch))

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "products.update"]),
        ~p"/staff/b/#{branch}/integrations/yandex-eda"
      )

    refute has_element?(lv, "#yandex-eda-access")

    lv
    |> form("#yandex-eda-product-#{product.id}")
    |> render_change(%{"product_id" => product.id, "enabled" => "false", "price" => "250,50"})

    assert %{enabled: false, price: 25_050} = Products.get(:yandex_eda, product.id)
  end

  test "a reader cannot change the branch", %{conn: conn} do
    branch = yandex_branch()

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read"]),
        ~p"/staff/b/#{branch}/integrations/yandex-eda"
      )

    assert has_element?(lv, "#yandex_eda_enabled[disabled]")
  end

  test "a reader cannot run the shared connection check", %{conn: conn} do
    push_credentials()
    branch = yandex_branch()
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn _conn ->
      send(test_pid, :external_call)
      flunk("the external API must not be called")
    end)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read"]),
        ~p"/staff/b/#{branch}/integrations/yandex-eda"
      )

    refute has_element?(lv, "#yandex-eda-health-check")
    render_async(lv)

    lv |> with_target("#yandex-eda-health") |> render_hook("check")

    refute_received :external_call
    assert Delivest.Integrations.Health.get(:yandex_eda, nil) == nil
    assert Delivest.Integrations.Journal.list(:yandex_eda, nil) == []
  end

  test "the queue offers a separate channel pause only to authorized operators", %{conn: conn} do
    push_credentials()
    branch = yandex_branch()
    permissions = ~w(orders.read orders.update integrations.read)

    {:ok, reader, _} = live(sign_in(conn, branch, permissions), ~p"/staff/b/#{branch}/orders")
    refute has_element?(reader, "#intake-yandex-eda-pause")

    {:ok, editor, _} =
      live(sign_in(conn, branch, ["stops.update" | permissions]), ~p"/staff/b/#{branch}/orders")

    assert has_element?(
             editor,
             ~s(#intake-yandex-eda-pause[href="/staff/b/#{branch.slug}/integrations/yandex-eda#yandex-eda-pause"])
           )

    assert Delivest.Intake.accepting?(branch.id)
  end

  test "a branch editor pauses the branch and lifts the pause", %{conn: conn} do
    push_credentials()
    branch = yandex_branch()

    stub_push(%{
      "/v2/status" => %{
        "items" => [
          %{
            "vendorId" => branch.id,
            "blockId" => "7",
            "deliveryType" => "ddc",
            "from" => "2026-10-27T12:00:00+03:00",
            "availableToCancel" => true
          }
        ]
      }
    })

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "stops.update"]),
        ~p"/staff/b/#{branch}/integrations/yandex-eda"
      )

    assert render_async(lv) =~ "27.10 12:00"

    lv |> element("#yandex-eda-open-pause") |> render_click()
    lv |> element("#yandex-eda-pause-dialog [data-staff-dialog-cancel]") |> render_click()
    refute has_element?(lv, "#yandex-eda-pause-dialog")
    refute_received {:push, "/block", _}

    lv |> element("#yandex-eda-open-pause") |> render_click()
    lv |> form("#yandex-eda-pause-form", minutes: "60", tag: "too_busy") |> render_submit()
    assert_received {:push, "/block", %{"tag" => "too_busy"}}

    lv |> element("#yandex-eda-pause-7 button") |> render_click()
    assert_received {:push, "/unblock", %{"blockIds" => ["7"]}}
  end

  test "without push access the pause is hidden", %{conn: conn} do
    branch = yandex_branch()

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read"]),
        ~p"/staff/b/#{branch}/integrations/yandex-eda"
      )

    refute has_element?(lv, "#yandex-eda-pause")
  end

  test "orders are reconciled with the yandex history", %{conn: conn} do
    push_credentials()
    branch = yandex_branch()

    stub_push(%{
      "/v1/orders-history" => %{
        "orders" => [%{"eats_id" => "260427-lost", "status" => "NEW", "items_cost" => 450}]
      }
    })

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["integrations.read", "orders.read"]),
        ~p"/staff/b/#{branch}/integrations/yandex-eda"
      )

    lv
    |> form("#yandex-eda-reconcile", date: Date.to_iso8601(Date.utc_today()))
    |> render_submit()

    html = render_async(lv)

    assert html =~ "Orders in Yandex: 1, differences: 1"
    assert has_element?(lv, "#yandex-eda-reconciliation-260427-lost", "No such order here")
  end
end
