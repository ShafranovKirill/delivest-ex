defmodule DelivestWeb.Client.Auth.AuthController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  require Logger

  alias Delivest.Identity
  alias Delivest.Identity.{AccountDeletion, PhoneConfirmations}
  alias Delivest.Mobile.{Registry, Session, Sessions}
  alias DelivestWeb.ClientToken
  alias DelivestWeb.Helpers.{ApiError, CookieHelper}
  alias DelivestWeb.Schemas.AuthSchemas
  alias DelivestWeb.Schemas.ErrorSchemas.ErrorResponse
  alias OpenApiSpex.Schema

  @deletion_request %Schema{
    type: :object,
    nullable: true,
    properties: %{
      id: %Schema{type: :string, format: :uuid},
      status: %Schema{type: :string, enum: ["submitted"]},
      submitted_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :status, :submitted_at]
  }
  @deletion_status %Schema{
    type: :object,
    properties: %{data: @deletion_request},
    required: [:data]
  }
  @deletion_auth [
    "x-delivest-app-id": [in: :header, type: :string, required: true]
  ]
  @deletion_auth_and_confirmation [
                                    id: [in: :path, type: :string, required: true]
                                  ] ++ @deletion_auth

  operation(:start,
    summary: "Запросить подтверждение номера звонком",
    description: "Клиент должен позвонить с указанного номера на `call_number`.",
    tags: ["Auth"],
    request_body: {"Номер телефона", "application/json", AuthSchemas.StartCallRequest},
    responses: [
      ok: {"Ожидается звонок", "application/json", AuthSchemas.StartCallResponse},
      forbidden: {"Вход отключён", "application/json", ErrorResponse},
      unprocessable_entity: {"Некорректный номер", "application/json", ErrorResponse},
      service_unavailable: {"Сервис звонков недоступен", "application/json", ErrorResponse},
      too_many_requests: {"Слишком много запросов", "application/json", ErrorResponse}
    ]
  )

  def start(conn, params) do
    case Identity.start_client_auth(params["phone"], session_id(conn)) do
      {:ok, confirmation, call_number} ->
        render(conn, :start,
          confirmation: confirmation,
          call_number: call_number,
          expires_in: PhoneConfirmations.ttl_minutes() * 60
        )

      {:error, reason} ->
        render_error(conn, reason)
    end
  end

  operation(:confirm_code,
    summary: "Подтвердить номер кодом флеш-звонка",
    description:
      "Режим flash: клиенту позвонили, код — последние 4 цифры входящего номера. Три попытки, потом нужен новый звонок.",
    tags: ["Auth"],
    parameters: [id: [in: :path, type: :string, description: "confirmation_id"]],
    request_body: {"Код", "application/json", AuthSchemas.ConfirmCodeRequest},
    responses: [
      ok:
        {"Код верный, можно вызывать complete", "application/json", AuthSchemas.SessionResponse},
      forbidden: {"Вход отключён", "application/json", ErrorResponse},
      not_found: {"Подтверждение не найдено или истекло", "application/json", ErrorResponse},
      unprocessable_entity: {"Неверный код", "application/json", ErrorResponse},
      too_many_requests: {"Попытки закончились", "application/json", ErrorResponse}
    ]
  )

  def confirm_code(conn, %{"id" => id} = params) do
    case Identity.confirm_client_code(id, session_id(conn), params["code"]) do
      :ok -> render(conn, :confirmed)
      {:error, reason} -> render_error(conn, reason)
    end
  end

  operation(:complete,
    summary: "Проверить подтверждение и войти",
    description: "Пока звонка не было — 202 и `status: pending`. После звонка — токены.",
    tags: ["Auth"],
    parameters: [id: [in: :path, type: :string, description: "confirmation_id"]],
    responses: [
      ok: {"Номер подтверждён", "application/json", AuthSchemas.SessionResponse},
      accepted: {"Ожидается звонок", "application/json", AuthSchemas.SessionResponse},
      not_found: {"Подтверждение не найдено или истекло", "application/json", ErrorResponse},
      forbidden: {"Вход отключён или клиент заблокирован", "application/json", ErrorResponse},
      service_unavailable: {"Не удалось завершить вход", "application/json", ErrorResponse}
    ]
  )

  def complete(conn, %{"id" => id}) do
    case Identity.complete_client_auth(id, session_id(conn)) do
      {:ok, client} ->
        render(conn, :session, client: client, tokens: ClientToken.issue(client.id))

      {:error, :pending} ->
        conn |> put_status(:accepted) |> render(:pending)

      {:error, reason} ->
        render_error(conn, reason)
    end
  end

  operation(:refresh,
    summary: "Обновить токены",
    tags: ["Auth"],
    request_body: {"Refresh-токен", "application/json", AuthSchemas.RefreshRequest},
    responses: [
      ok: {"Новые токены", "application/json", AuthSchemas.SessionResponse},
      unauthorized: {"Токен недействителен", "application/json", ErrorResponse},
      forbidden: {"Вход отключён или клиент заблокирован", "application/json", ErrorResponse}
    ]
  )

  def refresh(conn, params) do
    with token when is_binary(token) <- params["refresh_token"],
         {:ok, client_id} <- ClientToken.verify_refresh(token),
         {:ok, client} <- Identity.fetch_authenticated_client(client_id) do
      render(conn, :session, client: client, tokens: ClientToken.issue(client.id))
    else
      {:error, reason} when reason in [:client_blocked, :auth_disabled] ->
        render_error(conn, reason)

      _ ->
        render_error(conn, :invalid_refresh_token)
    end
  end

  operation(:mobile_complete,
    summary: "Complete Android sign-in",
    tags: ["Android"],
    parameters: [
      id: [in: :path, type: :string],
      "x-delivest-app-id": [in: :header, type: :string]
    ],
    request_body: {"Installation", "application/json", AuthSchemas.MobileInstallationRequest},
    responses: [
      ok: {"Device session", "application/json", AuthSchemas.SessionResponse},
      accepted: {"Pending call", "application/json", AuthSchemas.SessionResponse},
      unauthorized: {"Unknown app or installation", "application/json", ErrorResponse},
      forbidden: {"Sign-in disabled or client blocked", "application/json", ErrorResponse},
      not_found: {"Confirmation unavailable", "application/json", ErrorResponse},
      too_many_requests: {"Rate limited", "application/json", ErrorResponse}
    ]
  )

  def mobile_complete(conn, %{"id" => id} = params) do
    with %Delivest.Mobile.Application{} = app <- Registry.lookup(conn),
         {:ok, installation} <- Ecto.UUID.cast(params["installation_id"]),
         {:ok, client} <- Identity.complete_client_auth(id, session_id(conn)),
         {:ok, tokens} <- Sessions.open(app, client.id, installation) do
      conn |> no_store() |> render(:session, client: client, tokens: tokens)
    else
      {:error, :pending} ->
        conn |> put_status(:accepted) |> render(:pending)

      {:error, reason} when reason in [:not_found, :auth_disabled, :client_blocked] ->
        render_error(conn, reason)

      _ ->
        mobile_unauthorized(conn)
    end
  end

  operation(:mobile_refresh,
    summary: "Rotate an Android refresh token",
    tags: ["Android"],
    request_body: {"Rotation", "application/json", AuthSchemas.MobileRefreshRequest},
    responses: [
      ok: {"Device session", "application/json", AuthSchemas.SessionResponse},
      unauthorized: {"Invalid token", "application/json", ErrorResponse}
    ]
  )

  def mobile_refresh(conn, params) do
    with %Delivest.Mobile.Application{} = app <- Registry.lookup(conn),
         {:ok, {client, tokens}} <-
           Sessions.refresh(app, params["refresh_token"], params["rotation_id"]) do
      conn |> no_store() |> render(:session, client: client, tokens: tokens)
    else
      _ -> mobile_unauthorized(conn)
    end
  end

  operation(:mobile_logout,
    summary: "Revoke an Android device session",
    tags: ["Android"],
    request_body: {"Device refresh token", "application/json", AuthSchemas.RefreshRequest},
    responses: [
      no_content: "Session revoked",
      unauthorized: {"Invalid token", "application/json", ErrorResponse}
    ]
  )

  def mobile_logout(conn, params) do
    with %Delivest.Mobile.Application{} = app <- Registry.lookup(conn),
         {:ok, :ok} <- Sessions.logout(app, params["refresh_token"]) do
      send_resp(no_store(conn), :no_content, "")
    else
      _ -> mobile_unauthorized(conn)
    end
  end

  operation(:account_deletion_status,
    summary: "Read the guest's account deletion request",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: @deletion_auth,
    responses: [
      ok: {"Current request or null", "application/json", @deletion_status},
      unauthorized: {"Invalid Android session", "application/json", ErrorResponse}
    ]
  )

  def account_deletion_status(conn, _params) do
    with_mobile_session(conn, fn conn, session ->
      deletion_receipt(conn, AccountDeletion.status(session))
    end)
  end

  operation(:start_account_deletion,
    summary: "Confirm the current phone to request account deletion",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: @deletion_auth,
    responses: [
      ok:
        {"Phone challenge or an existing request", "application/json",
         %Schema{oneOf: [AuthSchemas.StartCallResponse, @deletion_status]}},
      unauthorized: {"Invalid Android session", "application/json", ErrorResponse},
      service_unavailable: {"Call unavailable", "application/json", ErrorResponse},
      too_many_requests: {"Rate limited", "application/json", ErrorResponse}
    ]
  )

  def start_account_deletion(conn, _params) do
    with_mobile_session(conn, fn conn, session ->
      case AccountDeletion.start(session, conn.assigns.current_client) do
        {:ok, confirmation, call_number} ->
          expires_at =
            DateTime.add(confirmation.inserted_at, PhoneConfirmations.ttl_minutes(), :minute)

          expires_in = max(0, DateTime.diff(expires_at, DateTime.utc_now(:second)))

          render(conn, :start,
            confirmation: confirmation,
            call_number: call_number,
            expires_in: expires_in
          )

        {:submitted, request} ->
          deletion_receipt(conn, request)

        {:error, reason} ->
          render_error(conn, reason)
      end
    end)
  end

  operation(:confirm_account_deletion,
    summary: "Verify a flash-call code for an account deletion request",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: @deletion_auth_and_confirmation,
    request_body: {"Code", "application/json", AuthSchemas.ConfirmCodeRequest},
    responses: [
      ok: {"Confirmed", "application/json", AuthSchemas.SessionResponse},
      unauthorized: {"Invalid Android session", "application/json", ErrorResponse},
      not_found: {"Challenge unavailable", "application/json", ErrorResponse},
      unprocessable_entity: {"Invalid code", "application/json", ErrorResponse},
      too_many_requests: {"Rate limited", "application/json", ErrorResponse}
    ]
  )

  def confirm_account_deletion(conn, %{"id" => id} = params) do
    with_mobile_session(conn, fn conn, session ->
      case AccountDeletion.confirm_code(session, id, params["code"]) do
        :ok -> render(conn, :confirmed)
        {:error, reason} -> render_error(conn, reason)
      end
    end)
  end

  operation(:complete_account_deletion,
    summary: "Submit an account deletion request after confirming the phone",
    tags: ["Android"],
    security: [%{"bearer" => []}],
    parameters: @deletion_auth_and_confirmation,
    responses: [
      ok: {"Submitted", "application/json", @deletion_status},
      accepted: {"Pending call", "application/json", AuthSchemas.SessionResponse},
      unauthorized: {"Invalid Android session", "application/json", ErrorResponse},
      not_found: {"Challenge unavailable", "application/json", ErrorResponse}
    ]
  )

  def complete_account_deletion(conn, %{"id" => id}) do
    with_mobile_session(conn, fn conn, session ->
      case AccountDeletion.complete(session, id) do
        {:ok, request} -> deletion_receipt(conn, request)
        {:error, :pending} -> conn |> put_status(:accepted) |> render(:pending)
        {:error, :unauthorized} -> mobile_unauthorized(conn)
        {:error, reason} -> render_error(conn, reason)
      end
    end)
  end

  defp with_mobile_session(%{assigns: %{mobile_session: %Session{} = session}} = conn, action),
    do: action.(no_store(conn), session)

  defp with_mobile_session(conn, _action), do: mobile_unauthorized(conn)

  defp deletion_receipt(conn, nil), do: json(conn, %{data: nil})

  defp deletion_receipt(conn, request),
    do:
      json(conn, %{
        data: %{id: request.id, status: "submitted", submitted_at: request.submitted_at}
      })

  defp no_store(conn), do: put_resp_header(conn, "cache-control", "no-store")

  defp mobile_unauthorized(conn),
    do:
      ApiError.send_error(no_store(conn), :unauthorized, :unauthorized, "Invalid Android session")

  defp session_id(conn), do: CookieHelper.get_cookie(conn, "session_id")

  defp render_error(conn, :invalid_phone),
    do: ApiError.send_error(conn, :unprocessable_entity, :invalid_phone, "Invalid phone")

  defp render_error(conn, {:rate_limited, seconds}) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> ApiError.send_error(:too_many_requests, :too_many_requests, "Too many requests", %{
      retry_after: seconds
    })
  end

  defp render_error(conn, {:invalid_code, attempts_left}),
    do:
      ApiError.send_error(conn, :unprocessable_entity, :invalid_code, "Invalid code", %{
        attempts_left: attempts_left
      })

  defp render_error(conn, :attempts_exhausted),
    do: ApiError.send_error(conn, :too_many_requests, :attempts_exhausted, "No attempts left")

  defp render_error(conn, :not_found),
    do: ApiError.send_error(conn, :not_found, :confirmation_not_found, "Confirmation not found")

  defp render_error(conn, :auth_disabled),
    do: ApiError.send_error(conn, :forbidden, :auth_disabled, "Sign in is turned off")

  defp render_error(conn, :client_blocked),
    do: ApiError.send_error(conn, :forbidden, :client_blocked, "Client blocked")

  defp render_error(conn, :invalid_refresh_token),
    do: ApiError.send_error(conn, :unauthorized, :invalid_refresh_token, "Invalid refresh token")

  defp render_error(conn, reason) do
    Logger.error("Client auth failed: #{inspect(reason)}")
    ApiError.send_error(conn, :service_unavailable, :call_failed, "Failed to request a call")
  end
end
