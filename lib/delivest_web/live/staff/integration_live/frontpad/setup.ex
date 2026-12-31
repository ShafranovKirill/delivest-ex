defmodule DelivestWeb.Staff.IntegrationLive.Frontpad.Setup do
  use DelivestWeb, :html

  alias Delivest.Integrations.{Channels, Crm, Frontpad}
  alias Delivest.Integrations.Crm.BranchSettings
  alias DelivestWeb.Staff.OrderLive.OrderHelpers
  alias DelivestWeb.Staff.SectionTabs

  attr :form, Phoenix.HTML.Form, required: true
  attr :crm, BranchSettings, required: true
  attr :active_provider, :atom, default: nil
  attr :can_edit, :boolean, required: true

  def settings_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id="frontpad-settings"
      phx-change="validate"
      data-staff-dirty="save"
      phx-submit="save"
      class="rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
    >
      <div class="space-y-4">
        <p
          :if={@active_provider && @active_provider != :frontpad}
          id="frontpad-provider-switch"
          class="text-xs text-warning"
        >
          {gettext(
            "Orders are now sent to %{crm}. Turning this on will switch sending to Frontpad.",
            crm: Crm.provider_name(@active_provider)
          )}
        </p>

        <.inputs_for :let={frontpad} field={@form[:frontpad]}>
          <SectionTabs.section_tabs id="frontpad-sections" label={gettext("Frontpad settings")}>
            <:panel key="connection" label={gettext("Connection")}>
              <fieldset disabled={!@can_edit}>
                <div class="grid gap-4 sm:grid-cols-2">
                  <.input
                    field={frontpad[:api_key]}
                    type="password"
                    value=""
                    autocomplete="new-password"
                    placeholder={if(api_key?(@crm), do: gettext("Saved key ••••••••"), else: "")}
                    label={gettext("Frontpad API Key")}
                  />
                  <.input
                    field={frontpad[:affiliate]}
                    type="text"
                    label={gettext("Frontpad Branch ID")}
                  />
                </div>
              </fieldset>
            </:panel>
            <:panel key="sending" label={gettext("Sending orders")}>
              <fieldset disabled={!@can_edit}>
                <div class="space-y-1">
                  <.input
                    field={frontpad[:price_override]}
                    type="checkbox"
                    label={gettext("Send discounted prices to Frontpad")}
                  />
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Enable only when «price change on order» is turned on for products in Frontpad. Otherwise the order discount is sent as a single amount."
                    )}
                  </p>
                </div>

                <div class="space-y-1">
                  <.input
                    field={frontpad[:delivery_article]}
                    type="text"
                    inputmode="numeric"
                    label={gettext("Delivery article")}
                  />
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Article of the «Delivery» product in Frontpad with «price change on order» turned on. The delivery price goes as its line. Without it the price is written into the order note."
                    )}
                  </p>
                </div>

                <div class="space-y-1">
                  <.input
                    field={frontpad[:sync_stops]}
                    type="checkbox"
                    label={gettext("Take the stop list from Frontpad")}
                  />
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Every 10 minutes products from the Frontpad stop list become unavailable in the app. They are lifted in Frontpad."
                    )}
                  </p>
                </div>
              </fieldset>
            </:panel>
            <:panel key="statuses" label={gettext("Statuses")}>
              <fieldset disabled={!@can_edit}>
                <div class="space-y-1">
                  <.input
                    field={frontpad[:status_reconciliation]}
                    type="checkbox"
                    label={gettext("Check Frontpad order status before closing")}
                  />
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "With Frontpad approval, we check a confirmed order 30 minutes after its deadline and again at closing. At closing, we cancel an order that has not reached Ready if Frontpad confirms it is still not ready or cannot find it. Paid orders and orders with a payment in progress require manual review."
                    )}
                  </p>
                </div>

                <div class="space-y-2">
                  <p class="text-sm font-medium">{gettext("Frontpad status codes")}</p>
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Codes from the Frontpad status reference. Customers see the matching status of their order."
                    )}
                  </p>
                  <.inputs_for :let={codes} field={frontpad[:statuses]}>
                    <div class="grid grid-cols-2 gap-2 sm:grid-cols-6">
                      <.input
                        :for={status <- Frontpad.StatusCodes.statuses()}
                        field={codes[status]}
                        type="text"
                        inputmode="numeric"
                        label={OrderHelpers.status_label(status)}
                      />
                    </div>
                  </.inputs_for>
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Frontpad reports at most %{count} statuses per order. If all are filled, «Confirmed» is not reported: the app marks the order confirmed once Frontpad takes it.",
                      count: Frontpad.StatusCodes.hook_limit()
                    )}
                  </p>
                </div>
              </fieldset>
            </:panel>
            <:panel key="payments" label={gettext("Payment methods")}>
              <fieldset disabled={!@can_edit}>
                <div id="frontpad-payments" class="space-y-2">
                  <p class="text-sm font-medium">{gettext("Frontpad payment codes")}</p>
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Codes from the Frontpad «Payment options» reference. Empty: cash is 1, card is 2, online payment goes as card."
                    )}
                  </p>
                  <.inputs_for :let={codes} field={frontpad[:payments]}>
                    <div class="grid grid-cols-2 gap-2 sm:grid-cols-6">
                      <.input
                        :for={method <- Frontpad.PaymentCodes.methods()}
                        field={codes[method]}
                        type="text"
                        inputmode="numeric"
                        placeholder={Frontpad.PaymentCodes.default(method)}
                        label={OrderHelpers.payment_label(method)}
                      />
                    </div>
                  </.inputs_for>
                </div>
              </fieldset>
            </:panel>
            <:panel key="tags" label={gettext("Order marks")}>
              <fieldset disabled={!@can_edit}>
                <div id="frontpad-tags" class="space-y-2">
                  <p class="text-sm font-medium">{gettext("Frontpad order marks")}</p>
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "Codes from the Frontpad «Order marks» reference. The order gets the mark of its source and, if paid online, the paid mark. Leave empty to send no mark."
                    )}
                  </p>
                  <.inputs_for :let={codes} field={frontpad[:tags]}>
                    <div class="grid grid-cols-2 gap-2 sm:grid-cols-6">
                      <.input
                        :for={mark <- Frontpad.TagCodes.marks()}
                        field={codes[mark]}
                        type="text"
                        inputmode="numeric"
                        label={mark_label(mark)}
                      />
                    </div>
                  </.inputs_for>
                </div>
              </fieldset>
            </:panel>
          </SectionTabs.section_tabs>
        </.inputs_for>

        <div :if={@crm.frontpad.webhook_token} id="frontpad-webhook" class="space-y-1">
          <p class="text-sm font-medium">{gettext("Webhook URL for Frontpad API settings")}</p>
          <code class="block break-all rounded bg-base-200 p-2 text-xs">
            {Frontpad.webhook_url(@crm.frontpad.webhook_token)}
          </code>
        </div>
      </div>
    </.form>
    """
  end

  attr :crm, BranchSettings, required: true
  attr :branch, :map, required: true

  def guide(assigns) do
    ~H"""
    <details
      id="frontpad-guide"
      class="group rounded-box border border-base-300 bg-base-100"
      open={!api_key?(@crm)}
    >
      <summary class="flex cursor-pointer items-center gap-2 p-4 font-bold sm:px-6">
        <.icon name="hero-book-open" class="size-5 text-primary" />
        {gettext("How to connect Frontpad")}
        <.icon
          name="hero-chevron-down"
          class="ml-auto size-4 transition-transform group-open:rotate-180"
        />
      </summary>
      <ol class="list-decimal space-y-3 px-4 pb-5 pl-10 text-sm sm:px-6 sm:pl-12">
        <li>
          {gettext(
            "Frontpad: «Settings» → «General» → turn the API on. Copy the secret into «Frontpad API Key» below."
          )}
        </li>
        <li>
          {gettext(
            "If Frontpad has several branches, put the code of this one into «Frontpad Branch ID»."
          )}
        </li>
        <li>
          {gettext(
            "Give every product sold in the app a unique numeric article in Frontpad and enter it in the product card of the app, field «Frontpad ID». The «Check» tab shows what is missing."
          )}
        </li>
        <li>
          {gettext(
            "Reference «Order statuses»: you need statuses for preparing, ready, on the way, completed and cancelled. Enter their API codes in «Frontpad status codes»."
          )}
        </li>
        <li>
          {gettext(
            "Reference «Payment options»: create «Cash», «Card on delivery» and «Paid online». Enter their API codes in «Frontpad payment codes»."
          )}
        </li>
        <li>
          {gettext(
            "Reference «Order marks»: create «App», «Admin», «Yandex Eda» and «Paid online». Enter their API codes in «Frontpad order marks», so the cashier sees where the order came from."
          )}
        </li>
        <li>
          {gettext(
            "Save the settings, copy the webhook URL below into the Frontpad API settings and restart the Frontpad program. Without it order statuses do not come back."
          )}
        </li>
        <li>
          {gettext(
            "Turn on «Send orders to Frontpad». On the «Order routes» page choose which sources go to Frontpad: the app and the admin by default, Yandex Eda only if it is not connected to Frontpad directly."
          )}
          <.link
            navigate={~p"/staff/b/#{@branch}/integrations/routes"}
            class="staff-link staff-link-primary"
          >
            {gettext("Order routes")}
          </.link>
        </li>
        <li>
          {gettext(
            "Optional: «Take the stop list from Frontpad» to hide products stopped in Frontpad from the app and Yandex Eda."
          )}
        </li>
        <li>
          {gettext(
            "Place a test order in the app: it should appear in Frontpad with the right payment and mark, and its status should change here when changed in Frontpad."
          )}
        </li>
      </ol>
    </details>
    """
  end

  defp mark_label(:paid_online), do: gettext("Paid online")

  defp mark_label(:app), do: gettext("App")

  defp mark_label(:staff), do: gettext("Admin")

  defp mark_label(source), do: Channels.name(source)

  defp api_key?(crm), do: crm.frontpad && crm.frontpad.api_key not in [nil, ""]
end
