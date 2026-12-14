# Run with mix run --no-compile --no-start scripts/local_admin_operations_demo.exs.
defmodule LocalAdminOperationsDemo do
  import Ecto.Query

  alias Delivest.Repo
  alias Delivest.Couriers.Delivery
  alias Delivest.Identity.{Branch, Role, Staff}
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Net.{Modifier, ModifierGroup, Product, ProductModifierGroup}
  alias Delivest.Oms.{Cart, Order, OrderItem, OrderTransition}
  alias Delivest.Oms.Order.Address
  alias Delivest.Payments.Payment

  @source "local_admin_operations_demo"
  @password "DemoPassword123!"
  @statuses [:created, :accepted, :preparing, :ready, :delivering, :completed]
  @scenarios [
    {9101, "Доставка ищет курьера", :ready, :cash, :searching, 15},
    {9102, "Доставка назначена", :ready, :card_offline, :assigned, 20},
    {9103, "Курьер в пути", :delivering, :cash, :picked_up, 12},
    {9104, "Просрочено на кухне", :preparing, :cash, nil, -8},
    {9105, "Готовится по графику", :preparing, :card_offline, nil, 28},
    {9106, "Предзаказ на кухню", :accepted, :card_offline, nil, 45},
    {9107, "Предзаказ на кухню", :accepted, :cash, nil, 55},
    {9108, "Наличные к сдаче", :completed, :cash, :delivered, -22},
    {9109, "Оплата на терминале", :completed, :card_offline, :delivered, -18}
  ]

  def run do
    config = Application.fetch_env!(:delivest, Repo)

    unless Mix.env() == :dev and config[:database] == "delivest_f01_demo_local" and
             config[:hostname] in ["127.0.0.1", "localhost"] and
             is_nil(config[:url]) and is_nil(config[:socket_dir]) and is_nil(config[:socket]) do
      raise "Operations fixtures require the local F01 demo database"
    end

    Logger.configure(level: :warning)
    {:ok, _} = Application.ensure_all_started(:argon2_elixir)

    {:ok, {:ok, {couriers, orders}}, _} =
      Ecto.Migrator.with_repo(Repo, fn _repo ->
        Repo.transaction(fn ->
          Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [@source])
          seed()
        end)
      end)

    for courier <- couriers,
        do: IO.puts("Courier #{courier.login} · #{courier.name} · #{courier.id}")

    for {order, delivery} <- orders do
      IO.puts(
        "#{order.number} · #{order.status} · #{order.id} · #{order.comment}" <>
          if(delivery, do: " · #{delivery.status} · #{delivery.id}", else: "")
      )
    end
  end

  defp seed do
    branch = Repo.get_by!(where(Branch, [b], is_nil(b.deleted_at)), slug: "demo-center")
    info = Repo.get_by!(BranchInfo, branch_id: branch.id)
    admin = Repo.get_by!(where(Staff, [s], is_nil(s.deleted_at)), login: "demo_admin")
    role = Repo.get_by!(Role, name: "Курьер")
    %BranchInfo{kitchen: %{enabled: true, lead_minutes: lead_minutes}} = info
    ["orders.deliver"] = role.permissions
    [anna, yousef] = couriers = seed_couriers(branch, role)
    now = DateTime.utc_now(:second)

    business_date =
      now |> DateTime.shift_zone!(info.timezone || "Europe/Moscow") |> DateTime.to_date()

    orders =
      for {number, note, status, method, delivery_status, offset} <- @scenarios do
        courier = if(delivery_status == :assigned, do: anna, else: yousef)
        number_key = "DEMO-OPS-#{number}"

        order =
          Repo.get_by(Order, branch_id: branch.id, source: @source, number: number_key) ||
            create_order(
              branch,
              admin,
              courier,
              %{
                number: number,
                number_key: number_key,
                note: note,
                status: status,
                method: method
              },
              delivery_status,
              {now, business_date, lead_minutes, offset}
            )

        delivery =
          Repo.one(
            from d in Delivery,
              where: d.order_id == ^order.id,
              order_by: [desc: d.inserted_at],
              limit: 1
          )

        {order, delivery}
      end

    {couriers, orders}
  end

  defp seed_couriers(branch, role) do
    for {login, name, phone} <- [
          {"demo_courier_anna", "Анна Романова", "+74950000971"},
          {"demo_courier_yousef", "Юсеф Саид", "+74950000972"}
        ] do
      Repo.get_by(where(Staff, [s], is_nil(s.deleted_at)), login: login) ||
        %Staff{}
        |> Staff.changeset(%{
          login: login,
          name: name,
          phone: phone,
          password: @password,
          role_id: role.id,
          branches: [branch]
        })
        |> Repo.insert!()
    end
  end

  defp create_order(branch, admin, courier, scenario, delivery_status, timing) do
    %{number: number, number_key: number_key, note: note, status: status, method: method} =
      scenario

    {now, business_date, lead_minutes, offset} = timing
    {fulfillment, address, delivery_fee} = destination(delivery_status, number)
    cook_offset = if(status == :accepted, do: lead_minutes + offset, else: offset)
    cook_by = DateTime.add(now, cook_offset, :minute)
    inserted_at = DateTime.add(now, -34, :minute)

    items = [
      item("preview-20261112-1-2", 2, [{"Размер", "Большой"}, {"Добавки", "Сыр"}]),
      item("preview-20261112-5-1", 1, [{"Сироп", "Карамель"}])
    ]

    subtotal = Enum.sum_by(items, &(&1.price * &1.quantity))

    cart =
      Repo.insert!(%Cart{
        branch_id: branch.id,
        session_id: number_key,
        fulfillment_type: Atom.to_string(fulfillment),
        expires_at: DateTime.add(now, 1, :day)
      })

    order =
      Repo.insert!(%Order{
        branch_id: branch.id,
        cart_id: cart.id,
        number: number_key,
        daily_number: number,
        business_date: business_date,
        customer_name: "Демо · #{note}",
        customer_phone: "+7495000#{number}",
        persons: 2,
        status: status,
        fulfillment_type: fulfillment,
        payment_method: method,
        source: @source,
        subtotal_amount: subtotal,
        delivery_amount: delivery_fee,
        total_amount: subtotal + delivery_fee,
        cook_by: cook_by,
        estimated_ready_at: cook_by,
        promised_delivery_at: promised_delivery_at(fulfillment, cook_by, status, now),
        delivered_at: if(status == :completed, do: now),
        address: address,
        comment: note,
        inserted_at: inserted_at,
        updated_at: now
      })

    for attrs <- items do
      %OrderItem{order_id: order.id} |> OrderItem.changeset(attrs) |> Repo.insert!()
    end

    transitions =
      @statuses
      |> Enum.take_while(&(&1 != status))
      |> then(&Enum.zip(&1, tl(@statuses)))
      |> Enum.with_index()
      |> Enum.map(fn {transition, index} ->
        at =
          inserted_at
          |> DateTime.add(index * 5, :minute)
          |> DateTime.to_unix(:microsecond)
          |> DateTime.from_unix!(:microsecond)

        OrderTransition.row(order, transition, :staff, admin.id, "Локальное демо", at)
      end)

    Repo.insert_all(OrderTransition, transitions)
    seed_delivery(order, delivery_status, courier, admin)
    seed_payment(order, courier, now)
    order
  end

  defp destination(nil, _number), do: {:pickup, nil, 0}

  defp destination(_delivery_status, number) do
    house = Integer.to_string(8 + rem(number, 10))

    {:delivery,
     %Address{
       city: "Москва",
       street: "Тверская улица",
       house: house,
       entrance: "2",
       floor: "3",
       apartment: "18",
       formatted: "Москва, Тверская улица, #{house}",
       latitude: 55.7622,
       longitude: 37.6071,
       comment: "Демо · вход со двора"
     }, 19_000}
  end

  defp promised_delivery_at(:pickup, _cook_by, _status, _now), do: nil

  defp promised_delivery_at(:delivery, _cook_by, :completed, now),
    do: DateTime.add(now, -4, :minute)

  defp promised_delivery_at(:delivery, cook_by, _status, _now),
    do: DateTime.add(cook_by, 18, :minute)

  defp item(slug, quantity, choices) do
    product =
      Product
      |> where([p], is_nil(p.deleted_at))
      |> Repo.get_by!(slug: slug)
      |> Repo.preload(:category)

    modifiers =
      for {group_name, name} <- choices do
        modifier =
          Repo.one!(
            from m in Modifier,
              join: g in ModifierGroup,
              on: m.group_id == g.id,
              join: x in ProductModifierGroup,
              on: x.group_id == g.id,
              where: x.product_id == ^product.id and g.name == ^group_name and m.name == ^name
          )

        %{modifier_id: modifier.id, group_name: group_name, name: name, price: modifier.price}
      end

    %{
      product_id: product.id,
      title: product.name,
      quantity: quantity,
      price: product.price + Enum.sum_by(modifiers, & &1.price),
      base_price: product.price,
      category_id: product.category_id,
      category_name: product.category && product.category.name,
      modifiers: modifiers
    }
  end

  defp seed_delivery(_order, nil, _courier, _admin), do: :ok

  defp seed_delivery(order, status, courier, admin) do
    delivery = order.id |> Delivery.new(order.branch_id, :staff) |> Repo.insert!()

    if status != :searching do
      changeset = Delivery.assign_changeset(delivery, courier, admin)

      changeset =
        if(status in [:picked_up, :delivered],
          do: Delivery.pick_up_changeset(changeset),
          else: changeset
        )

      changeset =
        if status == :delivered,
          do: Delivery.close_changeset(changeset, :delivered, :order_completed),
          else: changeset

      Repo.update!(changeset)
    end
  end

  defp seed_payment(order, courier, now) do
    paid? = order.status == :completed
    method = if(order.payment_method == :cash, do: :cash, else: :card)

    %Payment{}
    |> Payment.changeset(%{
      order_id: order.id,
      branch_id: order.branch_id,
      method: method,
      amount: order.total_amount,
      status: if(paid?, do: :paid, else: :pending),
      paid_at: if(paid?, do: now),
      collected_by_id: if(paid?, do: courier.id),
      fiscalized_by: :none
    })
    |> Repo.insert!()
  end
end

LocalAdminOperationsDemo.run()
