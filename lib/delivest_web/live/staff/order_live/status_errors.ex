defmodule DelivestWeb.Staff.OrderLive.StatusErrors do
  use Gettext, backend: DelivestWeb.Gettext

  alias Delivest.Oms.Order

  @statuses Map.new(Order.statuses(), &{to_string(&1), &1})

  def parse_status(value) do
    case Map.fetch(@statuses, value) do
      {:ok, status} -> {:ok, status}
      :error -> {:error, :invalid_status}
    end
  end

  def message({:error, reason}), do: message(reason)
  def message(:forbidden), do: gettext("Permission denied")
  def message(:not_found), do: gettext("Order not found")
  def message(:order_not_found), do: gettext("Order not found")
  def message(:order_locked), do: gettext("The order is managed by the CRM")
  def message(:awaiting_payment), do: gettext("The order is waiting for the online payment")

  def message(:online_payment_not_captured),
    do: gettext("Wait for YooKassa to confirm payment, then try again.")

  def message(:online_payment_amount_mismatch),
    do:
      gettext(
        "The YooKassa payment amount differs from the order total. Check the payment and refunds in the order."
      )

  def message(:paid),
    do: gettext("The payment is already handed over or receipted, refund it before reverting")

  def message(:refunded), do: gettext("The order has a refund, it cannot be restored")
  def message(:with_courier), do: gettext("The order is with the courier")
  def message(:nothing_to_revert), do: gettext("There is no step to revert")
  def message(:not_available), do: gettext("This order is not delivered by our couriers")
  def message(:disabled), do: gettext("Own couriers are disabled for this branch")
  def message(:already_searching), do: gettext("A courier is already being searched for")
  def message(:not_a_courier), do: gettext("This employee is not a courier of the branch")
  def message(:not_assigned), do: gettext("No courier is assigned")
  def message(:picked_up), do: gettext("The courier has already picked up the order")
  def message(:taken), do: gettext("Another courier has already taken this order")
  def message(:not_yours), do: gettext("This order is not yours")

  def message(:handed_to_courier),
    do: gettext("The courier has picked up the order, its status cannot be reverted")

  def message(:not_ready), do: gettext("The order is not ready yet")

  def message(:delivery_reason_required),
    do: gettext("Enter a reason for manual delivery confirmation")

  def message(:delivery_changed),
    do: gettext("The delivery has changed. Check its current status.")

  def message(:no_offers), do: gettext("Yandex Delivery has no offers for this address")
  def message(:not_configured), do: gettext("Yandex Delivery is not set up for this branch")

  def message(:branch_address_missing),
    do: gettext("Set the branch address and coordinates to call a Yandex courier")

  def message(:branch_phone_missing),
    do: gettext("Set the branch phone to call a Yandex courier")

  def message(:address_missing), do: gettext("The order has no delivery address")
  def message(:customer_phone_missing), do: gettext("The order has no customer phone")

  def message({:yandex_delivery, _status, code}) when is_binary(code),
    do: gettext("Yandex Delivery refused: %{code}", code: code)

  def message({:yandex_delivery, _status, _code}),
    do: gettext("Yandex Delivery is not responding, try again later")

  def message(reason)
      when reason in [:finished, :backward, :skipped_step, :unreachable, :transition_changed],
      do: gettext("The order status has already changed, refresh the page")

  def message(%Ecto.Changeset{} = changeset) do
    if Keyword.has_key?(changeset.errors, :revert_reason),
      do: gettext("Enter the reason for reverting"),
      else: gettext("Failed to update order")
  end

  def message(_reason), do: gettext("Failed to update order")
end
