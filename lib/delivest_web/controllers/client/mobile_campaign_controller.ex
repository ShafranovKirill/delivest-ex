defmodule DelivestWeb.Client.MobileCampaignController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Delivest.Mobile.Campaigns
  alias DelivestWeb.Schemas.ErrorSchemas.ErrorResponse
  alias OpenApiSpex.Schema

  operation(:open,
    summary: "Record one Android campaign opening for the authenticated guest",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: [id: [in: :path, type: :string]],
    responses: [
      ok:
        {"Campaign action", "application/json",
         %Schema{type: :object, properties: %{data: %Schema{type: :object, nullable: true}}}},
      not_found: {"Invalid or expired link", "application/json", ErrorResponse}
    ]
  )

  def open(conn, %{"id" => id}) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case Campaigns.open(conn.assigns.current_client.id, id, conn.assigns[:mobile_session]) do
      {:ok, cta} -> json(conn, %{data: cta})
      {:error, :not_found} -> send_resp(conn, :not_found, "")
    end
  end
end
