defmodule DelivestWeb.Client.CapabilitiesController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias DelivestWeb.Schemas.ClientCapabilitiesResponse

  operation(:show,
    summary: "Client API capabilities",
    description: "Public additive feature discovery for API version 1 clients.",
    tags: ["Client"],
    responses: [ok: {"Capabilities", "application/json", ClientCapabilitiesResponse}]
  )

  def show(conn, _params) do
    capabilities = %{
      api_version: 1,
      order_event_version: 1,
      money_unit: "kopeck",
      timestamp_format: "RFC3339",
      features: ["checkout_idempotency", "cart_revision"],
      saved_payment_methods_enabled:
        Delivest.Integrations.Yookassa.get_settings().saved_payment_methods_enabled == true,
      push: %{web_push: true, apns_fcm: false},
      deprecation: nil
    }

    capabilities =
      case Delivest.Mobile.Registry.lookup(conn) do
        nil ->
          capabilities

        app ->
          Map.put(capabilities, :android, %{
            app_id: app.app_id,
            contract_version: 1,
            device_sessions: true,
            rustore_push: Delivest.Mobile.Rustore.available?(app),
            update_url: app.rustore_url
          })
      end

    conn |> put_resp_header("cache-control", "no-store") |> json(capabilities)
  end
end
