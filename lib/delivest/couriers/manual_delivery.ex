defmodule Delivest.Couriers.ManualDelivery do
  @moduledoc "Checks and records a staff handover in the order status transaction."

  import Ecto.Query

  alias Delivest.Couriers.Delivery
  alias Delivest.Identity

  def check(_repo, _order, steps, by, _opts)
      when steps == [] or not is_tuple(by), do: {:ok, nil}

  def check(
        repo,
        %{id: _, branch_id: _, fulfillment_type: _} = order,
        steps,
        {:staff, staff},
        opts
      ) do
    if Enum.any?(steps, fn {_from, to} -> to in [:delivering, :completed] end) and
         order.fulfillment_type == :delivery do
      delivery =
        Delivery
        |> where([d], d.order_id == ^order.id and d.status in [:searching, :assigned, :picked_up])
        |> lock("FOR UPDATE")
        |> repo.one()

      case delivery do
        nil ->
          if Keyword.has_key?(opts, :delivery_id),
            do: {:error, :delivery_changed},
            else: {:ok, nil}

        %Delivery{id: id} = delivery ->
          reason = Keyword.get(opts, :reason)

          cond do
            Keyword.get(opts, :delivery_id) != id ->
              {:error, :delivery_changed}

            Identity.authorize_fresh(staff, "orders.update", order.branch_id) != :ok ->
              {:error, :forbidden}

            not is_binary(reason) or String.trim(reason) == "" ->
              {:error, :delivery_reason_required}

            true ->
              {:ok, delivery}
          end
      end
    else
      {:ok, nil}
    end
  end

  def check(_repo, _order, _steps, _by, _opts), do: {:ok, nil}

  def normalize_reason(opts, nil), do: opts

  def normalize_reason(opts, _delivery) do
    Keyword.update!(opts, :reason, &(String.trim(&1) |> String.slice(0, 300)))
  end

  def confirm(_repo, nil, _steps), do: :ok

  def confirm(repo, delivery, steps) do
    {_from, to} = List.last(steps)

    changeset =
      case to do
        :delivering ->
          changeset = Delivery.pick_up_changeset(delivery)

          if delivery.provider == :yandex,
            do:
              Ecto.Changeset.put_change(
                changeset,
                :details,
                Map.put(delivery.details || %{}, "manual_pickup", true)
              ),
            else: changeset

        :completed when delivery.provider == :yandex ->
          Ecto.Changeset.change(delivery,
            details: Map.put(delivery.details || %{}, "manual_delivered", true)
          )

        :completed ->
          Delivery.close_changeset(delivery, :delivered, nil)
      end

    case repo.update(changeset) do
      {:ok, _delivery} -> :ok
      error -> error
    end
  end
end
