defmodule Delivest.Integrations.YandexEda.OrderIntakeTest do
  use Delivest.DataCase, async: false

  import Delivest.YandexEdaFixtures

  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Channels.ChannelProduct
  alias Delivest.Integrations.Crm.BranchSettings, as: CrmSettings
  alias Delivest.Integrations.Frontpad
  alias Delivest.Integrations.Dadata.Settings, as: DadataSettings
  alias Delivest.Integrations.YandexEda
  alias Delivest.Net.ProductStop
  alias Delivest.Oms.Order

  setup do
    branch = yandex_branch()
    category = menu_category(branch)
    soup = menu_product(branch, category, name: "Суп", price: 30_000)
    tea = menu_product(branch, category, name: "Чай", price: 10_000)
    %{branch: branch, soup: soup, tea: tea}
  end

  test "an order is accepted with the prices of yandex", %{branch: branch, soup: soup, tea: tea} do
    params = order_params(branch, [{soup, 2}, tea], %{"paymentInfo" => pay(650)})

    assert {:ok, %Order{} = order} = YandexEda.create_order(params)
    order = Repo.preload(order, :items)

    assert order.source == "yandex_eda"
    assert order.status == :accepted
    assert order.fulfillment_type == :pickup
    assert order.payment_method == :online
    assert order.total_amount == 65_000
    assert order.channel.external_id == params["eatsId"]
    assert order.channel.platform == "YE"
    assert order.channel.details["phone"] == "+79990001122"
    assert order.comment =~ "Без лука"
    refute order.comment =~ "Cutlery"
    assert order.persons == 2

    assert [%{method: :aggregator, status: :paid, amount: 65_000, fiscalized_by: :aggregator}] =
             Delivest.Payments.list(order.id)

    assert order.customer_name
    assert order.customer_phone == "+79990001122"
    assert Enum.sort(Enum.map(order.items, & &1.quantity)) == [1, 2]
  end

  test "modifications of yandex become item modifiers", %{branch: branch, soup: soup} do
    params = order_params(branch, [soup], %{"paymentInfo" => pay(350)})

    params =
      update_in(params, ["items", Access.at(0)], fn item ->
        Map.merge(item, %{
          "price" => 300,
          "modifications" => [
            %{"id" => "sour-cream", "name" => "Сметана", "quantity" => 1, "price" => 50}
          ]
        })
      end)

    assert {:ok, %Order{} = order} = YandexEda.create_order(params)
    order = Repo.preload(order, items: :modifiers)

    assert [%{price: 35_000, modifiers: [%{name: "Сметана", price: 5_000, modifier_id: nil}]}] =
             order.items
  end

  test "the same eatsId returns the same order", %{branch: branch, soup: soup} do
    params = order_params(branch, [soup])

    assert {:ok, first} = YandexEda.create_order(params)
    assert {:ok, second} = YandexEda.create_order(params)
    assert first.id == second.id
  end

  test "an eatsId cannot replay an order from another restaurant", %{branch: branch, soup: soup} do
    params = order_params(branch, [soup])
    assert {:ok, first} = YandexEda.create_order(params)

    other = yandex_branch()

    assert {:error, :restaurant_not_found} =
             YandexEda.create_order(Map.put(params, "restaurantId", other.id))

    assert {:ok, replay} = YandexEda.create_order(params)
    assert replay.id == first.id
  end

  test "manual confirmation leaves the order new with a deadline" do
    branch = yandex_branch(accept_mode: :manual, accept_minutes: 7)
    product = menu_product(branch, menu_category(branch))

    assert {:ok, %Order{status: :created} = order} =
             YandexEda.create_order(order_params(branch, [product]))

    assert {:ok, deadline, _} = DateTime.from_iso8601(order.channel.details["accept_by"])
    assert DateTime.diff(deadline, DateTime.utc_now(), :minute) in 6..7
  end

  test "stopped and switched off products are unavailable", %{
    branch: branch,
    soup: soup,
    tea: tea
  } do
    Repo.insert!(%ProductStop{
      branch_id: branch.id,
      product_id: soup.id,
      source: ProductStop.manual()
    })

    Cachex.del(:stop_cache, branch.id)
    Repo.insert!(%ChannelProduct{channel: "yandex_eda", product_id: tea.id, enabled: false})

    assert {:error, {:unavailable, items}} =
             YandexEda.create_order(order_params(branch, [soup, tea]))

    assert items |> Enum.map(& &1.product_id) |> Enum.sort() == Enum.sort([soup.id, tea.id])
  end

  test "a timed-out CRM refresh still rejects only locally stopped goods", %{
    branch: branch,
    soup: soup,
    tea: tea
  } do
    branch_info = Repo.get_by!(BranchInfo, branch_id: branch.id)

    branch_info
    |> Ecto.Changeset.change(
      crm: %{
        enabled: true,
        provider: :frontpad,
        frontpad: %{api_key: "key", sync_stops: true}
      }
    )
    |> Repo.update!()

    Repo.insert!(%ProductStop{
      branch_id: branch.id,
      product_id: soup.id,
      source: ProductStop.manual()
    })

    Cachex.del(:stop_cache, branch.id)

    Cachex.put(:crm_cache, {:stops, branch.id}, %{
      synced_at: DateTime.add(DateTime.utc_now(), -31, :second)
    })

    test_pid = self()
    handler_id = "yandex-stop-degraded-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler_id,
        [:delivest, :yandex_eda, :stop_list, :degraded],
        fn _, measurements, metadata, _ ->
          send(test_pid, {:stop_degraded, measurements, metadata})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(test_pid, {:provider_started, self()})

      receive do
        :release -> Req.Test.json(conn, %{"result" => "success", "error" => "no_stops"})
      after
        5_000 -> Req.Test.json(conn, %{"result" => "success", "error" => "no_stops"})
      end
    end)

    assert {:error, {:unavailable, [item]}} =
             YandexEda.create_order(order_params(branch, [soup, tea]))

    assert item.product_id == soup.id
    assert_received {:provider_started, provider_pid}
    send(provider_pid, :release)

    assert_receive {:stop_degraded, %{snapshot_age_seconds: age},
                    %{branch_id: branch_id, reason: :timeout}}

    assert branch_id == branch.id
    assert age >= 31
  end

  test "CRM refresh failure accepts an otherwise available order", %{branch: branch, tea: tea} do
    branch_info = Repo.get_by!(BranchInfo, branch_id: branch.id)

    branch_info
    |> Ecto.Changeset.change(
      crm: %{
        enabled: true,
        provider: :frontpad,
        frontpad: %{api_key: "key", sync_stops: true}
      }
    )
    |> Repo.update!()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      Req.Test.json(conn, %{"result" => "error", "error" => "requests_limit"})
    end)

    assert {:ok, %Order{}} = YandexEda.create_order(order_params(branch, [tea]))
  end

  test "an unknown or disabled restaurant is not found", %{soup: soup} do
    branch = yandex_branch(enabled: false)

    assert {:error, :restaurant_not_found} =
             YandexEda.create_order(order_params(branch, [soup]))

    assert {:error, :restaurant_not_found} =
             YandexEda.create_order(order_params(%{id: Ecto.UUID.generate()}, [soup]))
  end

  test "a cash marketplace order goes to delivery with the change in the comment", %{
    branch: branch,
    soup: soup
  } do
    params =
      branch
      |> order_params([soup])
      |> marketplace()
      |> Map.put("paymentInfo", %{
        "paymentType" => "CASH",
        "itemsCost" => 300,
        "deliveryFee" => 99,
        "change" => 500
      })

    assert {:ok, %Order{} = order} = YandexEda.create_order(params)
    assert order.fulfillment_type == :delivery
    assert order.delivery_amount == 9900
    assert order.total_amount == 39_900
    assert order.payment_method == :cash
    assert order.address.formatted == "Москва, Тверская улица, 1"
    assert order.address.latitude == 55.757
    assert order.comment =~ "500"
  end

  test "marketplace intake does not wait for slow optional geolocation", %{
    branch: branch,
    soup: soup
  } do
    Repo.insert!(%DadataSettings{api_key: "key", enabled: true})
    test_pid = self()

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      send(test_pid, {:geolocation_started, self(), System.monotonic_time(:millisecond)})

      receive do
        :release -> Req.Test.json(conn, %{"suggestions" => []})
      after
        5_000 -> Req.Test.json(conn, %{"suggestions" => []})
      end
    end)

    handler = {__MODULE__, test_pid}

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        &__MODULE__.observe_order_sql/4,
        test_pid
      )

    {order, started, elapsed} =
      try do
        params = branch |> order_params([soup]) |> marketplace()
        started = System.monotonic_time(:millisecond)
        assert {:ok, %Order{} = order} = YandexEda.create_order(params)
        {order, started, System.monotonic_time(:millisecond) - started}
      after
        :telemetry.detach(handler)
      end

    assert_received {:geolocation_started, provider_pid, geolocation_started}
    send(provider_pid, :release)
    queries = collect_order_sql([])
    assert [{inserted, _, insert_time, true}] = Enum.filter(queries, &elem(&1, 3))

    queue_ms =
      Enum.sum_by(queries, &elem(&1, 1))
      |> System.convert_time_unit(:native, :millisecond)

    insert_ms = System.convert_time_unit(insert_time, :native, :millisecond)

    assert elapsed < 1_500,
           "intake took #{elapsed} ms, SQL queue #{queue_ms} ms, " <>
             "before geolocation #{geolocation_started - started} ms, " <>
             "geolocation start to order insert #{inserted - geolocation_started} ms, " <>
             "order insert SQL #{insert_ms} ms"

    assert order.address.formatted == "Москва, Тверская улица, 1"
    assert order.address.latitude == 55.757
    assert order.address.longitude == 37.613
  end

  @doc false
  def observe_order_sql(_event, measurements, metadata, owner) when owner == self() do
    insert? = String.starts_with?(metadata.query || "", ~s(INSERT INTO "orders"))

    send(owner, {
      :order_intake_sql,
      System.monotonic_time(:millisecond),
      Map.get(measurements, :queue_time, 0) || 0,
      measurements.query_time,
      insert?
    })
  end

  def observe_order_sql(_event, _measurements, _metadata, _owner), do: :ok

  defp collect_order_sql(queries) do
    receive do
      {:order_intake_sql, at, queue_time, query_time, insert?} ->
        collect_order_sql([{at, queue_time, query_time, insert?} | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  test "the order goes to the crm when yandex is one of its sources", %{soup: soup} do
    branch =
      yandex_branch([],
        crm: %CrmSettings{
          enabled: true,
          provider: :frontpad,
          sources: ["yandex_eda"],
          frontpad: %Frontpad.Settings{api_key: "key", webhook_token: "t"}
        }
      )

    product = menu_product(branch, menu_category(branch), price: soup.price)

    assert {:ok, %Order{status: :accepted, crm: %{provider: "frontpad"}}} =
             YandexEda.create_order(order_params(branch, [product]))
  end

  defp pay(cost), do: %{"paymentType" => "CARD", "itemsCost" => cost}
end
