defmodule DelivestWeb.Integrations.ZvonokWebhookController do
  use DelivestWeb, :controller

  def open_api_operation(action), do: DelivestWeb.ApiContracts.operation(__MODULE__, action)

  require Logger

  alias Delivest.Identity
  alias Delivest.Integrations.Zvonok

  def create(conn, %{"token" => token} = params) do
    if Zvonok.valid_webhook_token?(token) do
      call_id = params["call_id"] || params["ct_call_id"]
      phone = params["phone"] || params["ct_phone"]

      case Identity.confirm_client_call(call_id, phone) do
        :ok ->
          Logger.info("zvonok webhook confirmed call")
          json(conn, %{result: "success"})

        {:error, _reason} ->
          Logger.warning("zvonok webhook matched no pending sign-in")

          json(conn, %{result: "ignored"})
      end
    else
      Logger.warning("zvonok webhook with an unknown token")
      conn |> put_status(:not_found) |> json(%{result: "error"})
    end
  end
end
