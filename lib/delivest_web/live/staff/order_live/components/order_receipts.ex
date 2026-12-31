defmodule DelivestWeb.Staff.OrderLive.Components.OrderReceipts do
  use DelivestWeb, :html

  alias Delivest.Fiscal.Receipt
  alias Delivest.Identity

  attr :order_id, :any, required: true
  attr :receipts, :list, required: true
  attr :current_staff, :map, required: true
  attr :expanded, :boolean, required: true

  def receipts(%{receipts: [_ | _]} = assigns) do
    ~H"""
    <section class={@expanded && "order-card-detail-section"}>
      <h3 :if={@expanded} class="order-card-section-title">{gettext("Receipts")}</h3>
      <div class="overflow-x-auto">
        <table
          id={"order-receipts-#{@order_id}"}
          class="staff-table staff-table-xs"
          aria-label={gettext("Receipts")}
        >
          <thead>
            <tr>
              <th scope="col">{gettext("Receipt")}</th>
              <th scope="col" class="text-right">{gettext("Amount")}</th>
              <th scope="col">{gettext("Status")}</th>
              <th scope="col">{gettext("Actions")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={receipt <- @receipts} id={"receipt-#{receipt.id}"}>
              <td class="font-medium">{receipt_kind(receipt.kind)}</td>
              <td class="text-right tabular-nums whitespace-nowrap">
                {Delivest.Money.format(receipt.amount)}
              </td>
              <td>
                <span class={["staff-badge staff-badge-xs", receipt_badge(receipt.status)]}>
                  {receipt_status(receipt.status)}
                </span>
                <p
                  :if={receipt.status in [:fail, :wait] and is_binary(receipt.error)}
                  class="mt-1 text-error break-words"
                  title={receipt.error}
                >
                  {receipt.error}
                </p>
              </td>
              <td>
                <div class="flex flex-wrap gap-1">
                  <a
                    :if={Receipt.ofd_url(receipt)}
                    href={Receipt.ofd_url(receipt)}
                    target="_blank"
                    rel="noopener"
                    class="staff-link"
                  >
                    {gettext("Receipt")}
                  </a>
                  <.button
                    :if={
                      receipt.status == :fail and not retried?(@receipts, receipt) and
                        Identity.can?(@current_staff, "finance.receipts_retry")
                    }
                    variant="outline"
                    type="button"
                    phx-click="retry_receipt"
                    phx-disable-with={gettext("Saving…")}
                    phx-value-id={receipt.id}
                    class="staff-button-xs"
                  >
                    {gettext("Retry")}
                  </.button>
                  <.button
                    :if={
                      receipt.kind == :sell and receipt.status == :fail and
                        not retried?(@receipts, receipt) and
                        Identity.admin_staff?(@current_staff)
                    }
                    variant="outline"
                    type="button"
                    phx-click="correct_receipt"
                    phx-value-id={receipt.id}
                    class="staff-button-xs text-error"
                  >
                    {gettext("Correction")}
                  </.button>
                  <.button
                    :if={
                      receipt.kind == :sell and receipt.status == :done and
                        not refunded?(@receipts, receipt) and
                        Identity.can?(@current_staff, "finance.receipts_refund")
                    }
                    variant="outline"
                    type="button"
                    phx-click="refund_receipt"
                    phx-value-id={receipt.id}
                    class="staff-button-xs text-error"
                  >
                    {gettext("Issue a refund")}
                  </.button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  def receipts(assigns), do: ~H""

  defp receipt_kind(:sell), do: gettext("Sale receipt")
  defp receipt_kind(:sell_refund), do: gettext("Refund receipt")
  defp receipt_kind(_kind), do: gettext("Correction receipt")

  defp receipt_status(:pending), do: gettext("Sending")
  defp receipt_status(:wait), do: gettext("Processing")
  defp receipt_status(:done), do: gettext("Issued")
  defp receipt_status(:fail), do: gettext("Failed")

  defp receipt_badge(:done), do: "staff-badge-success"
  defp receipt_badge(:fail), do: "staff-badge-error"
  defp receipt_badge(_status), do: "staff-badge-warning"

  defp retried?(receipts, receipt),
    do:
      Enum.any?(
        receipts,
        &(&1.id != receipt.id and same_chain?(&1, receipt) and &1.stage == receipt.stage and
            &1.status != :fail and DateTime.compare(&1.inserted_at, receipt.inserted_at) != :lt)
      )

  defp same_chain?(other, receipt),
    do: other.kind == receipt.kind or (receipt.kind == :sell and other.kind == :sell_correction)

  defp refunded?(receipts, receipt),
    do: Enum.any?(receipts, &(&1.refund_of_id == receipt.id and &1.status != :fail))
end
