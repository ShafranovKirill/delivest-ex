defmodule DelivestWeb.Staff.PosLive.IndexTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory
  import Delivest.YandexEdaFixtures, only: [menu_category: 1, menu_product: 3]

  alias Delivest.{Payments, Pos, Repo}
  alias Delivest.Features.{Gate, Registry}
  alias Delivest.Oms.Order

  setup %{conn: conn} do
    branch = insert(:branch, is_active: true)

    cashier =
      insert(:staff, name: "Ольга", role: build(:role, permissions: ["orders.read", "pos.use"]))

    insert(:staff_branch, staff: cashier, branch: branch)
    category = menu_category(branch)
    product = menu_product(branch, category, price: 25_000)

    %{
      conn: init_test_session(conn, %{"staff_id" => cashier.id}),
      branch: branch,
      cashier: cashier,
      category: category,
      product: product
    }
  end

  test "the cashier sells for cash with change and the order goes to the kitchen", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.branch}/pos")

    assert has_element?(lv, "#main-sidebar")

    assert has_element?(
             lv,
             "#sidebar-group-orders[open] #sidebar-section-nav-pos[aria-current='page']"
           )

    assert has_element?(lv, "#staff-context-navigation #section-nav-pos[aria-current='page']")
    assert has_element?(lv, "#pos header #pos-tab-sale")
    assert has_element?(lv, "#pos header #pos-tab-handout")
    assert has_element?(lv, "#pos header #pos-fullscreen")
    assert has_element?(lv, "#pos header a[href='/staff/b/#{ctx.branch.slug}/orders']")

    lv |> element("#pos-product-#{ctx.category.id}-#{ctx.product.id}") |> render_click()
    lv |> element("#pos-product-#{ctx.category.id}-#{ctx.product.id}") |> render_click()
    lv |> element("#pos-type-pickup") |> render_click()
    assert lv |> element("#pos-check-total") |> render() =~ "500"

    lv |> element("#pos-pay") |> render_click()
    lv |> form("#pos-cash", %{cash: "1000"}) |> render_change()
    assert lv |> element("#pos-change") |> render() =~ "500"

    lv |> element("#pos-confirm") |> render_click()
    assert lv |> element("#pos-done-change") |> render() =~ "500"

    assert [%Order{source: "pos", status: :accepted, fulfillment_type: :pickup} = order] =
             Repo.all(Order)

    assert [%{method: :cash, status: :paid, amount: 50_000, cash_given: 100_000}] =
             Payments.list(order.id)

    lv |> element("#pos-next") |> render_click()
    assert lv |> element("#pos-check-total") |> render() =~ "0"

    order |> Ecto.Changeset.change(status: :ready) |> Repo.update!()
    assert [_ready] = Pos.ready(ctx.branch.id)
    send(lv.pid, {Delivest.Oms.Orders, [:order, :updated], order})

    render_click(lv, "screen", %{"to" => "handout"})
    lv |> element("#pos-ready-#{order.id}") |> render_click()
    assert Repo.reload!(order).status == :completed
  end

  test "popular and category tiles have unique IDs but add the same product", ctx do
    alias Delivest.Popular.Settings
    alias Delivest.Relations.Links

    Repo.insert!(%Settings{branch_id: ctx.branch.id, mode: :manual, show_in_menu: true})

    {:ok, _} =
      Repo.transaction(fn -> Links.popular_add!(Repo, ctx.product.id, ctx.branch.id, 0) end)

    Delivest.Net.Catalogs.clear_menu_cache(ctx.branch.id)

    {:ok, lv, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.branch}/pos")
    popular = "#pos-product-00000000-0000-4000-8000-000000000001-#{ctx.product.id}"
    category = "#pos-product-#{ctx.category.id}-#{ctx.product.id}"

    assert has_element?(lv, popular <> "[phx-value-id='#{ctx.product.id}']")
    assert has_element?(lv, category <> "[phx-value-id='#{ctx.product.id}']")
    lv |> element(popular) |> render_click()
    lv |> element(category) |> render_click()
    assert lv |> element("#pos-check-total") |> render() =~ "500"
  end

  test "card payment needs no cash", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.branch}/pos")
    lv |> element("#pos-product-#{ctx.category.id}-#{ctx.product.id}") |> render_click()
    lv |> element("#pos-pay") |> render_click()
    lv |> element("#pos-method-card") |> render_click()
    lv |> element("#pos-confirm") |> render_click()

    assert [%Order{fulfillment_type: :dine_in} = order] = Repo.all(Order)
    assert [%{method: :card, status: :paid}] = Payments.list(order.id)
  end

  test "zero cash blocks payment and another tab can recover the committed sale", ctx do
    {:ok, first, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.branch}/pos")
    first |> element("#pos-product-#{ctx.category.id}-#{ctx.product.id}") |> render_click()

    {:ok, second, _html} = live(ctx.conn, ~p"/staff/b/#{ctx.branch}/pos")
    first |> element("#pos-pay") |> render_click()
    second |> element("#pos-pay") |> render_click()

    first |> form("#pos-cash", %{cash: "0"}) |> render_change()
    assert has_element?(first, "#pos-confirm[disabled]")
    assert has_element?(first, "#pos-change", "Not enough")
    {:ok, original_cart} = Pos.cart(ctx.cashier, ctx.branch.id)
    render_click(first, "confirm", %{"cart" => original_cart.id})
    assert Repo.all(Order) == []

    first |> form("#pos-cash", %{cash: "300,50"}) |> render_change()
    first |> element("#pos-confirm") |> render_click()
    second |> element("#pos-confirm") |> render_click()

    assert has_element?(first, "#pos-done-change", "50,50")
    assert has_element?(second, "#pos-done-change", "50,50")
    assert [order] = Repo.all(Order)
    assert [%{cash_given: 30_050}] = Payments.list(order.id)
  end

  test "cashier can create a cash order with every optional capability disabled", ctx do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    for feature <- Registry.features(), scope_key <- ["franchise", "branch:" <> ctx.branch.id] do
      Repo.insert_all(
        Gate,
        [
          %{
            feature: feature,
            scope_key: scope_key,
            enabled: false,
            generation: 2,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: [set: [enabled: false, generation: 2]],
        conflict_target: [:feature, :scope_key]
      )
    end

    {:ok, lv, _} = live(ctx.conn, ~p"/staff/b/#{ctx.branch}/pos")
    lv |> element("#pos-product-#{ctx.category.id}-#{ctx.product.id}") |> render_click()
    lv |> element("#pos-pay") |> render_click()
    lv |> form("#pos-cash", %{cash: "500"}) |> render_change()
    lv |> element("#pos-confirm") |> render_click()

    assert [%Order{source: "pos", status: :accepted} = order] = Repo.all(Order)
    assert [%{method: :cash, status: :paid}] = Payments.list(order.id)
  end

  test "staff without the pos permission is turned away", ctx do
    staff = insert(:staff, role: build(:role, permissions: ["orders.read"]))
    insert(:staff_branch, staff: staff, branch: ctx.branch)
    conn = init_test_session(ctx.conn, %{"staff_id" => staff.id})
    assert {:error, {_kind, _redirect}} = live(conn, ~p"/staff/b/#{ctx.branch}/pos")
  end
end
