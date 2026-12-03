defmodule Delivest.Pos do
  import Ecto.Query

  alias Delivest.{Identity, Oms, Repo}
  alias Delivest.Identity.{Branch, Staff}
  alias Delivest.Gateway
  alias Delivest.Oms.{Cart, Order, Orders}
  alias Delivest.Payments.Payment

  @types ~w(dine_in pickup)
  @methods %{"cash" => "cash", "card" => "card_offline"}

  def available?(%Branch{} = branch), do: Gateway.own?(branch, :pos)

  def cart(%Staff{id: staff_id}, branch_id),
    do: Oms.get_or_create_cart(session_id: "pos:#{staff_id}", branch_id: branch_id)

  def checkout(%Staff{} = staff, cart, %{"fulfillment_type" => type, "method" => method} = params)
      when type in @types and is_map_key(@methods, method) do
    with :ok <- Identity.authorize(staff, "pos.use", cart.branch_id) do
      by = {:staff, staff}

      %{
        "cart_id" => cart.id,
        "branch_id" => cart.branch_id,
        "fulfillment_type" => type,
        "payment_method" => Map.fetch!(@methods, method),
        "cash_given" => if(method == "cash", do: params["cash_given"]),
        "staff_id" => staff.id
      }
      |> Oms.create_order(actor: staff, source: "pos", collect: by, advance: {:accepted, by})
    end
  end

  def checkout(nil, _cart, _params), do: {:error, :forbidden}
  def checkout(_staff, _cart, _params), do: {:error, :invalid_checkout}

  def completed_sale(%Staff{id: staff_id} = staff, branch_id, cart_id) do
    with :ok <- Identity.authorize(staff, "pos.use", branch_id),
         {:ok, cart_id} <- Ecto.UUID.cast(cart_id) do
      Repo.transaction(fn ->
        # Wait for checkout to release its cart lock before deciding whether the sale completed.
        cart =
          Repo.one(
            from c in Cart,
              where: c.id == ^cart_id and c.branch_id == ^branch_id,
              lock: "FOR SHARE"
          )

        order =
          cart &&
            Repo.get_by(Order,
              cart_id: cart.id,
              branch_id: branch_id,
              staff_id: staff_id,
              source: "pos"
            )

        case order do
          %Order{total_amount: 0} -> {order, nil}
          %Order{} -> {order, recorded_change(order, staff_id)}
          nil -> Repo.rollback(:sale_not_found)
        end
      end)
      |> case do
        {:ok, {order, change}} -> {:ok, order, change}
        error -> error
      end
    else
      _other -> {:error, :sale_not_found}
    end
  end

  def completed_sale(_staff, _branch_id, _cart_id), do: {:error, :sale_not_found}

  defp recorded_change(order, staff_id) do
    cash_given =
      Repo.one(
        from p in Payment,
          where: p.order_id == ^order.id and p.collected_by_id == ^staff_id,
          where: p.status == :paid and p.method == :cash,
          order_by: [asc: p.inserted_at],
          limit: 1,
          select: p.cash_given
      )

    change(order.total_amount, cash_given)
  end

  def change(total, cash_given) when is_integer(cash_given) and cash_given >= total,
    do: cash_given - total

  def change(_total, _cash_given), do: nil

  def ready(branch_id) do
    Repo.all(
      from(o in Order,
        where: o.branch_id == ^branch_id and is_nil(o.deleted_at),
        where: o.fulfillment_type in [:dine_in, :pickup] and o.status == :ready,
        order_by: [asc: o.updated_at]
      )
    )
  end

  def hand_out(staff, branch_id, order_id) do
    with :ok <- Identity.authorize(staff, "pos.use", branch_id) do
      case Orders.get_order(order_id) do
        %Order{branch_id: ^branch_id, status: :ready} = order ->
          Orders.advance_order(order, :completed, {:staff, staff})

        _other ->
          {:error, :not_found}
      end
    end
  end
end
