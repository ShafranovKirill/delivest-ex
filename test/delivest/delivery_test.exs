defmodule Delivest.DeliveryTest do
  use Delivest.DataCase, async: true

  import Delivest.Factory

  alias Delivest.{Delivery, Repo}
  alias Delivest.Identity.Branch.BranchInfo

  @square %{
    "type" => "Polygon",
    "coordinates" => [[[37.0, 55.0], [38.0, 55.0], [38.0, 56.0], [37.0, 56.0], [37.0, 55.0]]]
  }

  @inside {55.5, 37.5}
  @outside {54.0, 37.5}

  setup do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    %{branch: branch, staff: staff}
  end

  defp thresholds(pairs),
    do: for({from, price} <- pairs, do: %{"order_from" => from, "price" => price})

  describe "flat delivery" do
    test "is free without conditions", %{branch: branch} do
      assert {:ok, %{price: 0, min_order: 0, zone: nil}} = Delivery.quote(branch.id, nil, 100)
    end

    test "costs a fixed price and becomes free from a sum", %{branch: branch, staff: staff} do
      {:ok, _} =
        Delivery.update_settings(staff, branch.id, %{
          "mode" => "flat",
          "thresholds" => thresholds([{0, 200}, {1500, 0}])
        })

      assert {:ok, %{price: 200, free_from: 1500}} = Delivery.quote(branch.id, nil, 900)
      assert {:ok, %{price: 0, free_from: nil}} = Delivery.quote(branch.id, nil, 1500)
    end

    test "below the minimum is refused", %{branch: branch, staff: staff} do
      {:ok, _} =
        Delivery.update_settings(staff, branch.id, %{"thresholds" => thresholds([{700, 150}])})

      assert {:error, {:below_minimum, 700}} = Delivery.quote(branch.id, nil, 500)
    end
  end

  test "manual address uses the flat tariff in zones mode without coordinates", %{
    branch: branch,
    staff: staff
  } do
    {:ok, _} =
      Delivery.update_settings(staff, branch.id, %{
        "mode" => "zones",
        "map_address" => false,
        "thresholds" => thresholds([{0, 200}, {1500, 0}])
      })

    for {subtotal, price, free_from} <- [{1499, 200, 1500}, {1500, 0, nil}, {1800, 0, nil}] do
      assert {:ok, %{price: ^price, free_from: ^free_from, zone: nil}} =
               Delivery.quote(branch.id, nil, subtotal)
    end

    {:ok, _} =
      Delivery.update_settings(staff, branch.id, %{
        "thresholds" => thresholds([{0, 200}])
      })

    assert {:ok, %{price: 200, free_from: nil, zone: nil}} =
             Delivery.quote(branch.id, nil, 1800)
  end

  describe "zones" do
    setup %{branch: branch, staff: staff} do
      {:ok, _} = Delivery.update_settings(staff, branch.id, %{"mode" => "zones"})
      {:ok, zone} = Delivery.create_zone(staff, branch.id, @square)

      {:ok, zone} =
        Delivery.update_zone(staff, branch.id, zone.id, %{
          "thresholds" => thresholds([{500, 300}, {2000, 0}]),
          "delivery_minutes" => 50
        })

      %{zone: zone}
    end

    test "the price comes from the zone of the point", %{branch: branch, zone: zone} do
      assert {:ok, %{zone: found, price: 300, min_order: 500, free_from: 2000, minutes: 50}} =
               Delivery.quote(branch.id, @inside, 800)

      assert found.id == zone.id
    end

    test "a point on the left polygon edge follows the existing ray rule", %{
      branch: branch,
      zone: zone
    } do
      assert {:ok, %{zone: found}} = Delivery.quote(branch.id, {55.5, 37.0}, 800)
      assert found.id == zone.id
      assert %{status: :ok, zone_id: id} = Delivery.check(branch.id, {55.5, 37.0}, 800)
      assert id == zone.id

      assert {:error, :outside_zones} = Delivery.quote(branch.id, {55.5, 38.0}, 800)
      assert %{status: :outside_zones} = Delivery.check(branch.id, {55.5, 38.0}, 800)
    end

    test "minimum and free delivery thresholds change at exactly one kopeck", %{
      branch: branch,
      zone: zone
    } do
      assert {:error, {:below_minimum, 500}} = Delivery.quote(branch.id, @inside, 499)

      assert %{status: :below_minimum, min_order: 500, price: 300, zone_id: id} =
               Delivery.check(branch.id, @inside, 499)

      assert id == zone.id

      for subtotal <- [500, 501, 1999] do
        assert {:ok, %{price: 300, free_from: 2000}} =
                 Delivery.quote(branch.id, @inside, subtotal)

        assert %{status: :ok, price: 300, free_from: 2000} =
                 Delivery.check(branch.id, @inside, subtotal)
      end

      for subtotal <- [2000, 2001] do
        assert {:ok, %{price: 0, free_from: nil}} = Delivery.quote(branch.id, @inside, subtotal)

        assert %{status: :ok, price: 0, free_from: nil} =
                 Delivery.check(branch.id, @inside, subtotal)
      end
    end

    test "points outside the zones and without coordinates are refused", %{branch: branch} do
      assert {:error, :outside_zones} = Delivery.quote(branch.id, @outside, 800)
      assert {:error, :no_coordinates} = Delivery.quote(branch.id, nil, 800)
    end

    test "manual address uses flat thresholds while preserving zones", %{
      branch: branch,
      staff: staff
    } do
      {:ok, _} =
        Delivery.update_settings(staff, branch.id, %{
          "map_address" => false,
          "show_zones" => true,
          "thresholds" => thresholds([{0, 250}])
        })

      assert {:ok, %{price: 250, zone: nil}} = Delivery.quote(branch.id, nil, 800)
      assert [] = Delivery.list_public_zones(branch.id)
      assert %{mode: :zones} = Delivery.get_settings(branch.id)

      {:ok, _} = Delivery.update_settings(staff, branch.id, %{"map_address" => true})
      assert {:error, :no_coordinates} = Delivery.quote(branch.id, nil, 800)
    end

    test "disabled and deleted zones do not deliver", %{branch: branch, staff: staff, zone: zone} do
      {:ok, _} = Delivery.update_zone(staff, branch.id, zone.id, %{"enabled" => false})
      assert {:error, :outside_zones} = Delivery.quote(branch.id, @inside, 800)

      {:ok, _} = Delivery.update_zone(staff, branch.id, zone.id, %{"enabled" => true})
      {:ok, _} = Delivery.delete_zone(staff, branch.id, zone.id)
      assert {:error, :outside_zones} = Delivery.quote(branch.id, @inside, 800)
      assert [_deleted] = Delivery.list_all_zones(branch.id)
    end

    test "the first zone by position wins", %{branch: branch, staff: staff, zone: zone} do
      {:ok, inner} = Delivery.create_zone(staff, branch.id, @square)

      assert Enum.map(Delivery.list_zones(branch.id), &{&1.id, &1.position}) ==
               [{inner.id, 0}, {zone.id, 1}]

      assert {:ok, %{zone: found, price: 0}} = Delivery.quote(branch.id, @inside, 800)
      assert found.id == inner.id
      refute found.id == zone.id

      assert {:ok, _} = Delivery.reorder_zones(staff, branch.id, [zone.id, inner.id])

      assert Enum.map(Delivery.list_zones(branch.id), &{&1.id, &1.position}) ==
               [{zone.id, 0}, {inner.id, 1}]

      assert {:ok, %{zone: reordered, price: 300}} = Delivery.quote(branch.id, @inside, 800)
      assert reordered.id == zone.id
    end

    test "the winning zone alone determines the minimum", %{
      branch: branch,
      staff: staff,
      zone: zone
    } do
      {:ok, inner} = Delivery.create_zone(staff, branch.id, @square)

      {:ok, _} =
        Delivery.update_zone(staff, branch.id, inner.id, %{
          "thresholds" => thresholds([{1000, 100}])
        })

      assert {:error, {:below_minimum, 1000}} = Delivery.quote(branch.id, @inside, 800)

      assert %{status: :below_minimum, zone_id: id, price: 100} =
               Delivery.check(branch.id, @inside, 800)

      assert id == inner.id
      assert id != zone.id
    end

    test "reorder rejects missing, duplicate and cross-branch ids", %{
      branch: branch,
      staff: staff,
      zone: zone
    } do
      {:ok, second} = Delivery.create_zone(staff, branch.id, @square)
      other_branch = insert(:branch)
      {:ok, other} = Delivery.create_zone(staff, other_branch.id, @square)

      for ids <- [[zone.id], [zone.id, zone.id], [zone.id, other.id], ["bad", second.id]] do
        assert {:error, :invalid_zone_order} = Delivery.reorder_zones(staff, branch.id, ids)
      end

      assert Enum.map(Delivery.list_zones(branch.id), & &1.id) == [second.id, zone.id]

      assert {:error, :forbidden} =
               Delivery.reorder_zones(insert(:staff), branch.id, [zone.id, second.id])

      other_staff = insert(:staff, role: insert(:role, permissions: ["delivery.update"]))
      insert(:staff_branch, staff: other_staff, branch: other_branch)

      assert {:error, :forbidden} =
               Delivery.reorder_zones(other_staff, branch.id, [zone.id, second.id])
    end

    test "a new shape bumps the geometry version", %{branch: branch, staff: staff, zone: zone} do
      {:ok, same} = Delivery.update_zone_polygon(staff, branch.id, zone.id, @square)
      assert same.geometry_version == 1

      moved = put_in(@square, ["coordinates"], [[[37.0, 55.0], [39.0, 55.0], [38.0, 56.0]]])
      {:ok, changed} = Delivery.update_zone_polygon(staff, branch.id, zone.id, moved)
      assert changed.geometry_version == 2
      assert length(hd(changed.polygon["coordinates"])) == 4
    end

    test "broken shapes are refused", %{branch: branch, staff: staff} do
      line = %{"type" => "Polygon", "coordinates" => [[[37.0, 55.0], [38.0, 55.0]]]}
      assert {:error, changeset} = Delivery.create_zone(staff, branch.id, line)
      assert %{polygon: [_]} = errors_on(changeset)
      assert {:error, _} = Delivery.create_zone(staff, branch.id, %{"type" => "Point"})
    end
  end

  describe "outside the zones" do
    setup %{branch: branch, staff: staff} do
      {:ok, zone} = Delivery.create_zone(staff, branch.id, @square)

      {:ok, _} =
        Delivery.update_zone(staff, branch.id, zone.id, %{"thresholds" => thresholds([{0, 100}])})

      :ok
    end

    test "are delivered by the base conditions when allowed", %{branch: branch, staff: staff} do
      {:ok, _} =
        Delivery.update_settings(staff, branch.id, %{
          "mode" => "zones",
          "outside_zones" => true,
          "thresholds" => thresholds([{1000, 400}])
        })

      assert {:ok, %{zone: nil, price: 400, min_order: 1000}} =
               Delivery.quote(branch.id, @outside, 1200)

      assert {:error, {:below_minimum, 1000}} = Delivery.quote(branch.id, @outside, 500)
      assert {:ok, %{price: 100}} = Delivery.quote(branch.id, @inside, 500)
    end

    test "are refused by default", %{branch: branch, staff: staff} do
      {:ok, _} = Delivery.update_settings(staff, branch.id, %{"mode" => "zones"})
      assert {:error, :outside_zones} = Delivery.quote(branch.id, @outside, 1200)
    end
  end

  describe "radius zones" do
    setup %{branch: branch} do
      Repo.insert!(%BranchInfo{branch_id: branch.id, latitude: 52.97, longitude: 36.06})
      Cachex.clear(:branch_cache)
      :ok
    end

    test "cover the radius around the branch", %{branch: branch, staff: staff} do
      {:ok, _} = Delivery.update_settings(staff, branch.id, %{"mode" => "zones"})
      {:ok, zone} = Delivery.create_radius_zone(staff, branch.id, "5")

      assert zone.radius_km == 5.0
      assert zone.name =~ "5 км"
      assert {:ok, _} = Delivery.quote(branch.id, {52.97 + 4 / 111.32, 36.06}, 0)
      assert {:error, :outside_zones} = Delivery.quote(branch.id, {52.97 + 6 / 111.32, 36.06}, 0)

      {:ok, wider} = Delivery.update_zone(staff, branch.id, zone.id, %{"radius_km" => "7"})
      assert wider.radius_km == 7.0
      assert wider.geometry_version == 2
      assert {:ok, _} = Delivery.quote(branch.id, {52.97 + 6 / 111.32, 36.06}, 0)

      {:ok, drawn} = Delivery.update_zone_polygon(staff, branch.id, zone.id, @square)
      assert drawn.radius_km == nil
    end

    test "refuse a broken radius", %{branch: branch, staff: staff} do
      assert {:error, changeset} = Delivery.create_radius_zone(staff, branch.id, "0")
      assert %{radius_km: [_]} = errors_on(changeset)
    end

    test "need the branch point", %{staff: staff} do
      branch = insert(:branch)
      assert {:error, :no_branch_point} = Delivery.create_radius_zone(staff, branch.id, "5")
    end
  end

  test "customers see the zones only when allowed", %{branch: branch, staff: staff} do
    {:ok, zone} = Delivery.create_zone(staff, branch.id, @square)
    {:ok, hidden} = Delivery.create_zone(staff, branch.id, @square)
    {:ok, _} = Delivery.update_zone(staff, branch.id, hidden.id, %{"enabled" => false})

    {:ok, _} = Delivery.update_settings(staff, branch.id, %{"mode" => "zones"})
    assert [] = Delivery.list_public_zones(branch.id)

    {:ok, _} = Delivery.update_settings(staff, branch.id, %{"show_zones" => true})
    assert [%{id: id}] = Delivery.list_public_zones(branch.id)
    assert id == zone.id

    {:ok, _} = Delivery.update_settings(staff, branch.id, %{"mode" => "flat"})
    assert [] = Delivery.list_public_zones(branch.id)
  end

  test "only branch editors change delivery", %{branch: branch} do
    staff = insert(:staff)
    assert {:error, :forbidden} = Delivery.update_settings(staff, branch.id, %{"mode" => "zones"})
    assert {:error, :forbidden} = Delivery.create_zone(staff, branch.id, @square)
  end

  test "repeated order sums are refused", %{branch: branch, staff: staff} do
    assert {:error, changeset} =
             Delivery.update_settings(staff, branch.id, %{
               "thresholds" => thresholds([{0, 200}, {0, 100}])
             })

    assert %{thresholds: [_]} = errors_on(changeset)
  end
end
