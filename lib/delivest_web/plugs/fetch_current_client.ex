defmodule DelivestWeb.Plugs.FetchCurrentClient do
  @behaviour Plug
  import Plug.Conn

  alias Delivest.Identity
  alias Delivest.Mobile.{Registry, Sessions}
  alias DelivestWeb.ClientToken
  alias DelivestWeb.Helpers.ApiError

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    with token when is_binary(token) <- bearer_token(conn),
         true <- Identity.client_auth_enabled?() do
      case get_req_header(conn, "x-delivest-app-id") do
        [] -> authenticate(conn, token)
        _ -> authenticate_mobile(conn, token)
      end
    else
      _ -> assign(conn, :current_client, nil)
    end
  end

  defp authenticate(conn, token) do
    with {:ok, client_id} <- ClientToken.verify_access(token),
         {:ok, client} <- Identity.fetch_authenticated_client(client_id) do
      assign(conn, :current_client, client)
    else
      _ -> unauthorized(conn)
    end
  end

  defp authenticate_mobile(conn, token) do
    with %Delivest.Mobile.Application{} = app <- Registry.lookup(conn),
         {:ok, client, session} <- Sessions.authenticate(app, token) do
      conn
      |> assign(:current_client, client)
      |> assign(:mobile_session, session)
    else
      _ -> unauthorized(conn)
    end
  end

  defp unauthorized(conn) do
    conn
    |> ApiError.send_error(:unauthorized, :unauthorized, "Invalid or expired token")
    |> halt()
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token | _] -> token
      _ -> nil
    end
  end
end
