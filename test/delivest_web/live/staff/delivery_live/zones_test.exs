defmodule DelivestWeb.Staff.DeliveryLive.ZonesTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.Delivery
  alias Delivest.Identity.Branch.BranchInfo

  @square %{
    "type" => "Polygon",
    "coordinates" => [[[37.0, 55.0], [38.0, 55.0], [38.0, 56.0], [37.0, 56.0], [37.0, 55.0]]]
  }

  defp sign_in(conn, branch, permissions) do
    staff = insert(:staff, role: insert(:role, permissions: permissions))
    insert(:staff_branch, staff: staff, branch: branch)
    init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
  end

  test "flat delivery is saved from the three fields", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["delivery.read", "delivery.update"]),
        ~p"/staff/b/#{branch}/delivery/zones"
      )

    assert has_element?(lv, "#delivery-time-section")
    assert has_element?(lv, "#delivery-price-section")

    assert has_element?(
             lv,
             "#delivery-settings [class~='sm:grid-cols-3'] input[name='delivery[price]']:not([disabled])"
           )

    lv
    |> form("#delivery-settings",
      delivery: %{mode: "flat", min_order: "", price: "200", free_from: "1500"}
    )
    |> render_submit()

    assert_push_event(lv, "staff:form-saved", %{id: "delivery-settings"})

    assert %{mode: :flat, thresholds: thresholds} = Delivery.get_settings(branch.id)
    assert Enum.map(thresholds, &{&1.order_from, &1.price}) == [{0, 20_000}, {150_000, 0}]
  end

  test "manual delivery tariff remains editable and reloads in zones mode", %{conn: conn} do
    branch = insert(:branch)
    signed = sign_in(conn, branch, ["delivery.read", "delivery.update"])

    {:ok, lv, _} = live(signed, ~p"/staff/b/#{branch}/delivery/zones")

    lv
    |> form("#delivery-settings", delivery: %{mode: "zones"})
    |> render_submit()

    staff = insert(:staff, role: insert(:role, permissions: ["delivery.update"]))
    insert(:staff_branch, staff: staff, branch: branch)
    {:ok, _} = Delivery.update_settings(staff, branch.id, %{"map_address" => false})

    {:ok, reloaded, _} = live(signed, ~p"/staff/b/#{branch}/delivery/zones")
    assert has_element?(reloaded, "#delivery-settings input[name='delivery[price]']")

    reloaded
    |> form("#delivery-settings", delivery: %{price: "200", free_from: "1500"})
    |> render_submit()

    assert %{mode: :zones, map_address: false, thresholds: thresholds} =
             Delivery.get_settings(branch.id)

    assert Enum.map(thresholds, &{&1.order_from, &1.price}) == [{0, 20_000}, {150_000, 0}]
    {:ok, refreshed, _} = live(signed, ~p"/staff/b/#{branch}/delivery/zones")

    assert has_element?(
             refreshed,
             "#delivery-settings input[name='delivery[price]'][value='200']"
           )
  end

  test "zones are drawn, edited and deleted", %{conn: conn} do
    branch = insert(:branch)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["delivery.read", "delivery.update"]),
        ~p"/staff/b/#{branch}/delivery/zones"
      )

    lv |> form("#delivery-settings", delivery: %{mode: "zones"}) |> render_change()
    assert has_element?(lv, "#delivery-zone-map")

    lv |> form("#delivery-settings", delivery: %{mode: "zones"}) |> render_submit()
    assert %{mode: :zones} = Delivery.get_settings(branch.id)

    render_hook(lv, "zone_drawn", %{"polygon" => @square})
    assert [zone] = Delivery.list_zones(branch.id)
    refute has_element?(lv, "#delivery-zones-list-table th[data-column=reorder]")
    assert_push_event(lv, "zones:reset", %{selected: selected})
    assert selected == zone.id
    assert has_element?(lv, "#delivery-zone-form input[name='zone[price]']:not([disabled])")

    refute has_element?(
             lv,
             "#delivery-zone-form [class~='sm:grid-cols-3'] input[name='zone[price]']"
           )

    lv
    |> form("#delivery-zone-form",
      zone: %{
        name: "Центр",
        price: "150",
        min_order: "500",
        free_from: "",
        delivery_minutes: "40"
      }
    )
    |> render_submit()

    assert [
             %{
               name: "Центр",
               delivery_minutes: 40,
               thresholds: [%{order_from: 50_000, price: 15_000}]
             }
           ] =
             Delivery.list_zones(branch.id)

    assert has_element?(lv, "#delivery-zone-row-#{zone.id}", "150 ₽")

    moved =
      put_in(@square, ["coordinates"], [[[37.0, 55.0], [39.0, 55.0], [38.0, 56.0], [37.0, 55.0]]])

    render_hook(lv, "zone_shape", %{"id" => zone.id, "polygon" => moved})
    assert [%{geometry_version: 2}] = Delivery.list_zones(branch.id)

    lv |> element("#delivery-zone-form button[phx-click=delete_zone]") |> render_click()
    assert [] = Delivery.list_zones(branch.id)
  end

  test "zones are shown to customers, deliver outside and grow by radius", %{conn: conn} do
    branch = insert(:branch)
    Delivest.Repo.insert!(%BranchInfo{branch_id: branch.id, latitude: 52.97, longitude: 36.06})
    Cachex.clear(:branch_cache)

    {:ok, lv, _html} =
      live(
        sign_in(conn, branch, ["delivery.read", "delivery.update"]),
        ~p"/staff/b/#{branch}/delivery/zones"
      )

    lv |> form("#delivery-settings", delivery: %{mode: "zones"}) |> render_change()
    refute has_element?(lv, "#delivery-settings input[name='delivery[price]']")

    lv
    |> form("#delivery-settings", delivery: %{mode: "zones", outside_zones: "true"})
    |> render_change()

    lv
    |> form("#delivery-settings",
      delivery: %{mode: "zones", show_zones: "true", outside_zones: "true", price: "300"}
    )
    |> render_submit()

    assert %{mode: :zones, show_zones: true, outside_zones: true, thresholds: [%{price: 30_000}]} =
             Delivery.get_settings(branch.id)

    lv |> form("#delivery-radius-zone", %{radius: "5"}) |> render_submit()
    assert [%{radius_km: 5.0} = zone] = Delivery.list_zones(branch.id)

    lv |> form("#delivery-zone-form", zone: %{radius_km: "8"}) |> render_submit()
    assert [%{id: id, radius_km: 8.0}] = Delivery.list_zones(branch.id)
    assert id == zone.id
  end

  test "staff without branch editing only looks", %{conn: conn} do
    branch = insert(:branch)

    read_only = sign_in(conn, branch, ["delivery.read"])
    {:ok, flat, _html} = live(read_only, ~p"/staff/b/#{branch}/delivery/zones")
    assert has_element?(flat, "#delivery-settings input[name='delivery[price]'][disabled]")

    {:ok, _} =
      Delivery.update_settings(
        insert(:staff, role: insert(:role, permissions: ["admin"])),
        branch.id,
        %{"mode" => "zones"}
      )

    {:ok, lv, _html} =
      live(sign_in(conn, branch, ["delivery.read"]), ~p"/staff/b/#{branch}/delivery/zones")

    refute has_element?(lv, "#delivery-draw-zone")
    refute has_element?(lv, ".drag-handle")
    render_hook(lv, "zone_drawn", %{"polygon" => @square})
    assert [] = Delivery.list_zones(branch.id)
  end

  test "staff can move zones and the list follows priority", %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    {:ok, _} = Delivery.update_settings(staff, branch.id, %{"mode" => "zones"})
    {:ok, first} = Delivery.create_zone(staff, branch.id, @square)
    {:ok, second} = Delivery.create_zone(staff, branch.id, @square)

    {:ok, lv, _} =
      live(
        sign_in(conn, branch, ["delivery.read", "delivery.update"]),
        ~p"/staff/b/#{branch}/delivery/zones"
      )

    assert has_element?(lv, "#delivery-zones-list")
    assert has_element?(lv, "#delivery-zone-columns-actions #delivery-zones-list-columns")

    assert has_element?(
             lv,
             "#delivery-zone-row-#{second.id} > td:first-child[data-column=reorder] #drag-zone-#{second.id}.drag-handle[data-move-event=move_zone]"
           )

    lv
    |> element("#delivery-zones-list")
    |> render_hook("move_zone", %{"id" => second.id, "direction" => "down"})

    assert Enum.map(Delivery.list_zones(branch.id), & &1.id) == [first.id, second.id]
    assert_push_event(lv, "zones:reset", %{zones: [%{id: first_id}, %{id: second_id}]})
    assert {first_id, second_id} == {first.id, second.id}
  end
end
