defmodule DelivestWeb.Staff.OrderLive.Components.OrderPayments do
  use DelivestWeb, :html

  alias DelivestWeb.Staff.Formatters

  attr :order_id, :any, required: true
  attr :branch_id, :any, required: true
  attr :payments, :list, required: true

  def payments(%{payments: [_ | _]} = assigns) do
    ~H"""
    <section class="order-card-detail-section">
      <h3 class="order-card-section-title">{gettext("Payment")}</h3>
      <div class="overflow-x-auto">
        <table
          id={"order-payments-#{@order_id}"}
          class="staff-table staff-table-xs"
          aria-label={gettext("Payment")}
        >
          <thead>
            <tr>
              <th scope="col">{gettext("Payment method")}</th>
              <th scope="col" class="text-right">{gettext("Amount")}</th>
              <th scope="col">{gettext("Status")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={payment <- @payments} id={"payment-#{payment.id}"}>
              <td>
                <p class="font-medium">{method_label(payment.method)}</p>
                <p :if={payment.paid_at} class="text-base-content/65 tabular-nums">
                  {Formatters.order_time(payment.paid_at, @branch_id)}
                </p>
              </td>
              <td class="text-right tabular-nums">
                <p class="whitespace-nowrap">{Delivest.Money.format(payment.amount)}</p>
                <p
                  :if={payment.cash_given && payment.cash_given > payment.amount}
                  class="text-base-content/65"
                >
                  Сдача {Delivest.Money.format(payment.cash_given - payment.amount)}
                </p>
              </td>
              <td>
                <span class={["staff-badge staff-badge-xs", payment_status_badge(payment.status)]}>
                  {payment_status_label(payment.status)}
                </span>
                <p
                  :if={
                    payment.provider == "yookassa" and payment.status == :pending and
                      is_nil(payment.external_id) and
                      is_binary(payment.details["provider_attempted_at"])
                  }
                  class="mt-1 text-error"
                >
                  {gettext("Проверьте платёж в ЮKassa по ID %{id}", id: payment.id)}
                </p>
                <p
                  :for={refund <- payment.refunds}
                  class={["mt-1", refund.status != :failed && "text-error"]}
                >
                  {gettext("refund %{amount}", amount: Delivest.Money.format(refund.amount))}
                  <span :if={refund.status == :pending and not is_nil(refund.reconciliation_error)}>
                    {gettext("Проверьте возврат в ЮKassa по ID %{id}", id: refund.id)}
                  </span>
                </p>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  def payments(assigns), do: ~H""

  defp method_label(:cash), do: gettext("Cash")
  defp method_label(:card), do: gettext("Card")
  defp method_label(:online), do: gettext("Online")
  defp method_label(:sbp), do: gettext("SBP")
  defp method_label(:certificate), do: gettext("Certificate")
  defp method_label(:aggregator), do: gettext("Aggregator")

  defp payment_status_label(:pending), do: gettext("Awaiting payment")
  defp payment_status_label(:authorized), do: gettext("Authorized")
  defp payment_status_label(:paid), do: gettext("Paid")
  defp payment_status_label(:failed), do: gettext("Failed")
  defp payment_status_label(:cancelled), do: gettext("Cancelled")

  defp payment_status_badge(:paid), do: "staff-badge-success"
  defp payment_status_badge(:pending), do: "staff-badge-ghost"
  defp payment_status_badge(:authorized), do: "staff-badge-info"
  defp payment_status_badge(_status), do: "staff-badge-error"
end
