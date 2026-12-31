defmodule Delivest.AnalyticsTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.Analytics
  alias Delivest.Relations
  alias Delivest.Oms.{Carts, Order, Orders}

  @branch_id "00000000-0000-4000-8000-0000000000a1"
  @other_branch_id "00000000-0000-4000-8000-0000000000b2"

  setup do
    insert(:branch, id: @branch_id)
    drinks = insert(:category, name: "Напитки")
    food = insert(:category, name: "Горячее")
    {:ok, _} = Relations.attach(Repo, @branch_id, :category, drinks.id)
    {:ok, _} = Relations.attach(Repo, @branch_id, :category, food.id)

    %{
      tea: insert_branch_product(@branch_id, name: "Чай", price: 100, category_id: drinks.id),
      khinkali:
        insert_branch_product(@branch_id, name: "Хинкали", price: 300, category_id: food.id),
      foreign: insert_branch_product(@other_branch_id, name: "Чужое", price: 999)
    }
  end

  defp order!(branch_id, lines, at, attrs \\ %{}) do
    {:ok, cart} =
      Carts.create_cart(%{session_id: "s-#{System.unique_integer()}", branch_id: branch_id})

    for {product, qty} <- lines, do: {:ok, _, _} = Carts.add_item(cart.id, product.id, qty)

    {:ok, order} =
      Orders.create_order(
        Map.merge(
          %{"cart_id" => cart.id, "fulfillment_type" => "pickup", "payment_method" => "cash"},
          attrs
        )
      )

    order |> Ecto.Changeset.change(inserted_at: at) |> Repo.update!()
  end

  test "summary counts only sold orders of the branch within the period", ctx do
    order!(@branch_id, [{ctx.tea, 2}, {ctx.khinkali, 1}], ~U[2026-10-18 22:30:00Z])
    order!(@branch_id, [{ctx.khinkali, 2}], ~U[2026-10-19 12:00:00Z])

    cancelled = order!(@branch_id, [{ctx.tea, 5}], ~U[2026-10-19 13:00:00Z])

    {:ok, _} = Orders.cancel_order(cancelled, :system, %{"cancel_reason" => "other"})

    deleted = order!(@branch_id, [{ctx.tea, 7}], ~U[2026-10-19 14:00:00Z])
    {:ok, _} = Orders.soft_delete_order(deleted)

    order!(@other_branch_id, [{ctx.foreign, 1}], ~U[2026-10-19 12:00:00Z])
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-20 12:00:00Z])

    summary = Analytics.summary(@branch_id, {~D[2026-10-19], ~D[2026-10-19]})

    assert summary.orders_count == 2
    assert summary.revenue == 2 * 100 + 300 + 2 * 300
    assert summary.avg_check == 550
    assert summary.items_sold == 5
    assert summary.cancelled_count == 1
  end

  test "dashboard comparison stops at the same branch-local time", ctx do
    date = ~D[2026-10-19]
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 09:00:00Z])
    order!(@branch_id, [{ctx.khinkali, 1}], ~U[2026-10-19 11:00:00Z])

    cancelled = order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 09:30:00Z])
    {:ok, _} = Orders.cancel_order(cancelled, :system, %{"cancel_reason" => "other"})

    assert %{
             revenue: 100,
             orders_count: 1,
             avg_check: 100,
             cancelled_count: 1
           } = Analytics.dashboard_summary_to(@branch_id, date, ~T[13:00:00])
  end

  test "hour and sold order filters match the local hourly chart", ctx do
    date = ~D[2026-10-19]
    first = order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 09:15:00Z])
    order!(@branch_id, [{ctx.khinkali, 1}], ~U[2026-10-19 10:15:00Z])
    cancelled = order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 09:30:00Z])
    {:ok, _} = Orders.cancel_order(cancelled, :system, %{"cancel_reason" => "other"})

    filters = %{branch_id: @branch_id, date_from: date, date_to: date, hour: 12, sold: true}

    assert Enum.map(Orders.list_latest_orders(filters, 10), & &1.id) == [first.id]
    assert %{orders: 1} = Enum.at(Analytics.raw_hourly(@branch_id, {date, date}), 12)
  end

  test "daily fills empty days and buckets by local date", ctx do
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-18 22:30:00Z])

    assert [
             %{date: ~D[2026-10-18], orders: 0, revenue: 0},
             %{date: ~D[2026-10-19], orders: 1, revenue: 100},
             %{date: ~D[2026-10-20], orders: 0, revenue: 0}
           ] = Analytics.daily(@branch_id, {~D[2026-10-18], ~D[2026-10-20]})
  end

  test "hourly uses local hours", ctx do
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 09:15:00Z])

    hours = Analytics.hourly(@branch_id, {~D[2026-10-19], ~D[2026-10-19]})
    assert length(hours) == 24
    assert Enum.at(hours, 12) == %{hour: 12, orders: 1, revenue: 100}
  end

  test "top products and categories with shares", ctx do
    order!(@branch_id, [{ctx.tea, 3}, {ctx.khinkali, 1}], ~U[2026-10-19 12:00:00Z])
    order!(@branch_id, [{ctx.khinkali, 1}], ~U[2026-10-19 13:00:00Z])

    period = {~D[2026-10-19], ~D[2026-10-19]}

    assert [
             %{title: "Хинкали", quantity: 2, revenue: 600, orders: 2, share: 66.7},
             %{title: "Чай", quantity: 3, revenue: 300, orders: 1, share: 33.3}
           ] = Analytics.top_products(@branch_id, period)

    assert [%{title: "Чай"}, %{title: "Хинкали"}] =
             Analytics.top_products(@branch_id, period, sort_by: :quantity)

    assert [
             %{category_name: "Горячее", revenue: 600, quantity: 2},
             %{category_name: "Напитки", revenue: 300, quantity: 3}
           ] = Analytics.categories(@branch_id, period)
  end

  test "category snapshot survives catalog changes", ctx do
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 12:00:00Z])

    Repo.update_all(Delivest.Net.Category, set: [name: "Переименовано"])

    assert [%{category_name: "Напитки"}] =
             Analytics.categories(@branch_id, {~D[2026-10-19], ~D[2026-10-19]})
  end

  test "breakdown by fulfillment type", ctx do
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 12:00:00Z])

    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 12:00:00Z], %{
      "fulfillment_type" => "dine_in"
    })

    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 12:00:00Z], %{
      "fulfillment_type" => "dine_in"
    })

    assert [%{key: :dine_in, orders: 2, share: 66.7}, %{key: :pickup, orders: 1}] =
             Analytics.breakdown(@branch_id, {~D[2026-10-19], ~D[2026-10-19]}, :fulfillment_type)
  end

  test "client summary is limited to the given branches", ctx do
    client = insert(:client)
    first = order!(@branch_id, [{ctx.tea, 2}], ~U[2026-10-18 12:00:00Z])
    second = order!(@branch_id, [{ctx.khinkali, 1}], ~U[2026-10-19 12:00:00Z])
    other = order!(@other_branch_id, [{ctx.foreign, 1}], ~U[2026-10-19 12:00:00Z])

    for order <- [first, second, other] do
      Repo.update!(Ecto.Changeset.change(order, client_id: client.id))
    end

    all = Analytics.client_summary(client.id, :all)
    assert all.orders_count == 3
    assert all.spent == 200 + 300 + 999

    scoped = Analytics.client_summary(client.id, [@branch_id])
    assert scoped.orders_count == 2
    assert scoped.spent == 500
    assert scoped.avg_check == 250
    assert [%{title: "Чай", quantity: 2}, %{title: "Хинкали", quantity: 1}] = scoped.favourites
  end

  test "resolve_period presets" do
    today = Delivest.LocalTime.today()

    assert Analytics.resolve_period("today") == {today, today}
    assert Analytics.resolve_period("week") == {Date.add(today, -6), today}

    assert Analytics.resolve_period("custom", "2026-10-10", "2026-10-01") ==
             {~D[2026-10-01], ~D[2026-10-10]}

    assert Analytics.resolve_period("custom", "2024-01-01", "2025-01-01") ==
             {Date.add(today, -6), today}

    assert Analytics.previous_period({~D[2026-10-08], ~D[2026-10-14]}) ==
             {~D[2026-10-01], ~D[2026-10-07]}
  end

  test "custom periods normalize reversed dates and enforce the daily limit" do
    assert {:ok, {~D[2026-01-01], ~D[2026-12-31]}} =
             Analytics.validate_custom_period("2026-12-31", "2026-01-01")

    assert {:ok, {~D[2024-01-01], ~D[2024-12-31]}} =
             Analytics.validate_custom_period("2024-01-01", "2024-12-31")

    for {from, to} <- [
          {"bad", "2026-01-01"},
          {"", "2026-01-01"},
          {"2025-01-01", "2026-01-02"},
          {"0001-01-01", "0001-01-01"},
          {"9999-12-31", "10000-01-01"}
        ] do
      assert {:error, :invalid_period} = Analytics.validate_custom_period(from, to)
    end
  end

  test "daily rejects oversized and reversed direct ranges before materializing dates" do
    assert_raise ArgumentError, fn ->
      Analytics.daily(@branch_id, {~D[2025-01-01], ~D[2026-01-02]})
    end

    assert_raise ArgumentError, fn ->
      Analytics.daily(@branch_id, {~D[2026-01-02], ~D[2026-01-01]})
    end
  end

  test "order items keep their category", ctx do
    order = order!(@branch_id, [{ctx.khinkali, 1}], ~U[2026-10-19 12:00:00Z])
    [item] = Repo.preload(order, :items).items

    assert item.category_name == "Горячее"
    assert %Order{} = order
  end

  defp crm!(order, crm) do
    order
    |> Ecto.Changeset.change(status: crm_status(crm))
    |> Order.crm_changeset(Map.put(crm, :provider, "frontpad"))
    |> Repo.update!()
  end

  defp crm_status(%{remote_status: status}), do: String.to_existing_atom(status)
  defp crm_status(%{status: "sent"}), do: :accepted
  defp crm_status(_crm), do: :created

  test "crm orders cancelled remotely or never delivered are not sales", ctx do
    period = {~D[2026-10-19], ~D[2026-10-19]}

    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 10:00:00Z])
    |> crm!(%{status: "sent", remote_status: "completed"})

    order!(@branch_id, [{ctx.tea, 2}], ~U[2026-10-19 11:00:00Z])
    |> crm!(%{status: "sent", remote_status: "cancelled"})

    order!(@branch_id, [{ctx.tea, 3}], ~U[2026-10-19 12:00:00Z])
    |> crm!(%{status: "failed"})

    order!(@branch_id, [{ctx.tea, 4}], ~U[2026-10-19 13:00:00Z])
    |> crm!(%{status: "sent"})

    assert %{revenue: 500, orders_count: 2, cancelled_count: 1, lost_count: 1} =
             Analytics.summary(@branch_id, period)

    assert %{completed: 1, cancelled: 1, created: 1, accepted: 1} =
             Analytics.status_counts(@branch_id, period)
  end

  test "crm split counts crm sales and the time until the crm took the order", ctx do
    period = {~D[2026-10-19], ~D[2026-10-19]}

    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 10:00:00Z])
    |> crm!(%{status: "sent", sent_at: ~U[2026-10-19 10:00:20Z]})

    order!(@branch_id, [{ctx.tea, 2}], ~U[2026-10-19 11:00:00Z])
    |> crm!(%{status: "sent", sent_at: ~U[2026-10-19 11:01:00Z]})

    order!(@branch_id, [{ctx.tea, 3}], ~U[2026-10-19 12:00:00Z])
    |> crm!(%{status: "pending"})

    order!(@branch_id, [{ctx.tea, 4}], ~U[2026-10-19 13:00:00Z])

    assert %{crm_orders: 3, crm_revenue: 600, avg_confirm_seconds: 40} =
             Analytics.crm_split(@branch_id, period)
  end

  test "crm split without crm orders has no confirmation time", ctx do
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 10:00:00Z])

    assert %{crm_orders: 0, crm_revenue: 0, avg_confirm_seconds: nil} =
             Analytics.crm_split(@branch_id, {~D[2026-10-19], ~D[2026-10-19]})
  end

  test "network sales aggregate only the supplied unique branches with weighted totals", ctx do
    {:ok, _} =
      Delivest.Relations.create_relation(Repo, "Branch", @other_branch_id, "Product", ctx.tea.id)

    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 10:00:00Z])
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 11:00:00Z])
    order!(@other_branch_id, [{ctx.tea, 3}], ~U[2026-10-19 12:00:00Z])
    excluded = insert(:branch)
    excluded_product = insert_branch_product(excluded.id, price: 999)
    order!(excluded.id, [{excluded_product, 8}], ~U[2026-10-19 12:00:00Z])

    ids = [@branch_id, @other_branch_id, @branch_id]
    period = {~D[2026-10-19], ~D[2026-10-19]}

    assert %{orders_count: 3, revenue: 500, avg_check: 167, items_sold: 5} =
             Analytics.summary(ids, period)

    assert [%{product_id: id, orders: 3, quantity: 5, revenue: 500}] =
             Analytics.top_products(ids, period, limit: 1)

    assert id == ctx.tea.id

    assert [%{products: 1, orders: 3, quantity: 5, revenue: 500}] =
             Analytics.categories(ids, period)

    assert [%{key: :pickup, orders: 3, revenue: 500}] =
             Analytics.breakdown(ids, period, :fulfillment_type)

    assert %{created: 3} = Analytics.status_counts(ids, period)

    assert %{crm_orders: 0, crm_revenue: 0, avg_confirm_seconds: nil} =
             Analytics.crm_split(ids, period)
  end

  test "empty network scope never falls back to all branches", ctx do
    order!(@branch_id, [{ctx.tea, 1}], ~U[2026-10-19 10:00:00Z])
    period = {~D[2026-10-19], ~D[2026-10-19]}

    assert %{orders_count: 0, revenue: 0, avg_check: 0, items_sold: 0} =
             Analytics.summary([], period)

    assert %{crm_orders: 0, crm_revenue: 0} = Analytics.crm_split([], period)
    assert [] == Analytics.top_products([], period)
    assert [] == Analytics.categories([], period)
    assert [] == Analytics.breakdown([], period, :payment_method)
    assert %{} == Analytics.status_counts([], period)
    assert [%{date: ~D[2026-10-19], orders: 0, revenue: 0}] == Analytics.daily([], period)
    assert length(Analytics.hourly([], period)) == 24
    assert Enum.all?(Analytics.hourly([], period), &(&1.orders == 0 and &1.revenue == 0))
  end

  test "network series use one franchise day and hour across mixed branch zones" do
    west = insert(:branch)
    east = insert(:branch)

    Repo.insert!(%Delivest.Identity.Branch.BranchInfo{
      branch_id: west.id,
      timezone: "Europe/Moscow"
    })

    Repo.insert!(%Delivest.Identity.Branch.BranchInfo{
      branch_id: east.id,
      timezone: "Asia/Yekaterinburg"
    })

    west_product = insert_branch_product(west.id, price: 100)
    east_product = insert_branch_product(east.id, price: 300)
    # The same UTC instant is yesterday in Moscow and today in Yekaterinburg.
    order!(west.id, [{west_product, 1}], ~U[2026-10-18 20:30:00Z])
    order!(east.id, [{east_product, 1}], ~U[2026-10-18 20:30:00Z])
    order!(west.id, [{west_product, 1}], ~U[2026-10-19 10:00:00Z])
    order!(east.id, [{east_product, 1}], ~U[2026-10-19 08:00:00Z])
    scope = [west.id, east.id]
    period = {~D[2026-10-19], ~D[2026-10-19]}
    assert %{orders_count: 2, revenue: 400} = Analytics.summary(scope, period)
    assert [%{date: ~D[2026-10-19], orders: 2, revenue: 400}] = Analytics.daily(scope, period)
    hours = Analytics.hourly(scope, period)
    assert Enum.at(hours, 11) == %{hour: 11, orders: 1, revenue: 300}
    assert Enum.at(hours, 13) == %{hour: 13, orders: 1, revenue: 100}
  end
end
