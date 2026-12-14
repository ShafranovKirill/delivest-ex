defmodule DelivestWeb.Client.MobileDevicesController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Delivest.Mobile.{Devices, Session}
  alias DelivestWeb.Helpers.ApiError
  alias DelivestWeb.Schemas.ErrorSchemas.ErrorResponse
  alias OpenApiSpex.Schema

  @installation [installation_id: [in: :path, type: :string]]

  operation(:upsert,
    summary: "Register or rotate a RuStore address for this installation",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: @installation,
    request_body:
      {"Device", "application/json",
       %Schema{
         type: :object,
         properties: %{push_token: %Schema{type: :string}, allowed: %Schema{type: :boolean}},
         required: [:push_token, :allowed]
       }},
    responses: [
      no_content: "Registered",
      unprocessable_entity: {"Invalid device", "application/json", ErrorResponse}
    ]
  )

  def upsert(conn, params) do
    with {:ok, session} <- session(conn, params),
         {:ok, _device} <- Devices.put(session, params["push_token"], params["allowed"]) do
      send_resp(conn, :no_content, "")
    else
      {:error, :invalid_device} ->
        ApiError.send_error(conn, :unprocessable_entity, :invalid_device, "Invalid device")

      _ ->
        unauthorized(conn)
    end
  end

  operation(:delete,
    summary: "Remove the RuStore address for this installation",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: @installation,
    responses: [
      no_content: "Removed",
      unauthorized: {"Invalid session", "application/json", ErrorResponse}
    ]
  )

  def delete(conn, params) do
    with {:ok, session} <- session(conn, params) do
      :ok = Devices.delete(session)
      send_resp(conn, :no_content, "")
    else
      _ -> unauthorized(conn)
    end
  end

  defp session(
         %{assigns: %{mobile_session: %Session{installation_id: installation} = session}},
         %{"installation_id" => installation}
       ),
       do: {:ok, session}

  defp session(_conn, _params), do: {:error, :unauthorized}

  defp unauthorized(conn),
    do: ApiError.send_error(conn, :unauthorized, :unauthorized, "Invalid Android session")
end
