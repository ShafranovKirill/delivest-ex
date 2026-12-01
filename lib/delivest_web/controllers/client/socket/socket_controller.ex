defmodule DelivestWeb.Client.Socket.SocketController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias DelivestWeb.ClientToken
  alias DelivestWeb.Helpers.CookieHelper
  alias DelivestWeb.Schemas.SocketSchemas.SocketTokenResponse

  operation(:token,
    summary: "Токен для подключения к сокету",
    description:
      "Подключение: `/socket/websocket?token=...`. Для Android требуется действующая сессия устройства. Мобильный токен действует 60 секунд для подключения к каналу `orders` (событие `order`). Браузерные клиенты также могут подключаться к каналам витрины и `auth:<confirmation_id>` (событие `confirmed`, после него токены забираются через `/client/auth/call/{id}/complete`).",
    tags: ["Socket"],
    responses: [ok: {"Токен", "application/json", SocketTokenResponse}]
  )

  def token(%{assigns: %{mobile_session: session}} = conn, _params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> json(%{data: %{token: ClientToken.issue_mobile_order_socket(session)}})
  end

  def token(conn, _params) do
    case get_req_header(conn, "x-delivest-app-id") do
      [] ->
        client_id = conn.assigns.current_client && conn.assigns.current_client.id
        token = ClientToken.issue_socket(session_id(conn), client_id)
        json(conn, %{data: %{token: token}})

      _ ->
        send_resp(conn, :unauthorized, "")
    end
  end

  defp session_id(conn) do
    case conn.resp_cookies do
      %{"session_id" => %{value: value}} -> value
      _ -> CookieHelper.get_cookie(conn, "session_id")
    end
  end
end
