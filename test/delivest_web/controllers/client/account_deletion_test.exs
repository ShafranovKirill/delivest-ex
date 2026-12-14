defmodule DelivestWeb.Client.AccountDeletionTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory

  alias Delivest.Identity.{AccountDeletionRequest, Client, PhoneConfirmation, PhoneConfirmations}
  alias Delivest.Mobile.{Registry, Sessions}
  alias Delivest.Repo
  alias DelivestWeb.ClientToken

  setup do
    settings = insert(:zvonok_settings)
    guest = insert(:client)
    admin = insert(:staff, role: build(:role, permissions: ["admin"]))

    {:ok, app} =
      Registry.save(admin, "test", 0, %{
        application_id: "ru.delivest.test",
        brand: "Android Test",
        api_domain: "localhost",
        links_domain: "localhost",
        certificate_fingerprints: [List.duplicate("AB", 32) |> Enum.join(":")]
      })

    {:ok, tokens} = Sessions.open(app, guest.id, Ecto.UUID.generate())

    %{
      settings: settings,
      guest: guest,
      app: app,
      tokens: tokens,
      conn: mobile_conn(app, tokens)
    }
  end

  test "inbound confirms the signed-in phone and files one durable, private request", ctx do
    %{guest: guest, conn: conn, app: app} = ctx
    stub_inbound(12_345, guest.phone)

    assert %{"data" => nil} =
             conn |> get(~p"/client/mobile/account-deletion") |> json_response(200)

    assert %{"mode" => "inbound", "call_number" => "+78005553535", "confirmation_id" => id} =
             begin_challenge(conn, %{phone: "+79990000099"})

    assert %{"confirmation_id" => ^id, "expires_in" => expires_in} = begin_challenge(conn)
    assert 0 < expires_in and expires_in <= 600
    assert Repo.get!(PhoneConfirmation, id).phone == guest.phone
    assert %{"data" => %{"status" => "pending"}} = complete(conn, id) |> json_response(202)
    assert Repo.aggregate(AccountDeletionRequest, :count) == 0

    {:ok, another_installation} = Sessions.open(app, guest.id, Ecto.UUID.generate())
    second_device = mobile_conn(app, another_installation)
    other_guest = insert(:client)
    {:ok, other_tokens} = Sessions.open(app, other_guest.id, Ecto.UUID.generate())
    stranger = mobile_conn(app, other_tokens)

    assert %{"result" => "success"} = provider_callback(12_345, guest.phone)

    assert %{"error" => "confirmation_not_found"} =
             complete(second_device, id) |> json_response(404)

    assert %{"error" => "confirmation_not_found"} = complete(stranger, id) |> json_response(404)

    response = complete(conn, id)
    assert get_resp_header(response, "cache-control") == ["no-store"]

    assert %{
             "data" => %{"id" => request_id, "status" => "submitted", "submitted_at" => timestamp}
           } =
             submitted = json_response(response, 200)

    assert {:ok, _, 0} = DateTime.from_iso8601(timestamp)
    assert Repo.get!(AccountDeletionRequest, request_id).client_id == guest.id
    assert Repo.get!(PhoneConfirmation, id).consumed_at
    assert Repo.get!(Client, guest.id).deleted_at == nil
    assert complete(conn, id) |> json_response(200) == submitted

    assert second_device |> get(~p"/client/mobile/account-deletion") |> json_response(200) ==
             submitted

    assert %{"id" => ^request_id, "status" => "submitted"} = begin_challenge(second_device)

    assert %{"data" => nil} =
             stranger |> get(~p"/client/mobile/account-deletion") |> json_response(200)

    assert Repo.aggregate(AccountDeletionRequest, :count) == 1
  end

  test "flash challenge requires the code and a web login challenge cannot file a request", ctx do
    %{guest: guest, conn: conn, tokens: tokens, settings: settings} = ctx
    settings |> Ecto.Changeset.change(login_call_mode: :flash) |> Repo.update!()
    session_id = tokens.refresh_token |> String.split(".") |> hd()
    web_conn = build_conn() |> put_req_header("cookie", "session_id=" <> session_id)
    web_tokens = ClientToken.issue(guest.id)

    assert web_conn
           |> put_req_header("authorization", "Bearer " <> web_tokens.access_token)
           |> get(~p"/client/mobile/account-deletion")
           |> json_response(401)

    {:ok, login} =
      PhoneConfirmations.create(%{
        phone: guest.phone,
        session_id: session_id,
        call_id: "phone-login",
        mode: :flash,
        code: "4821"
      })

    assert %{"data" => %{"status" => "confirmed"}} =
             web_conn
             |> post(~p"/client/auth/call/#{login.id}/confirm", %{code: "4821"})
             |> json_response(200)

    assert %{"error" => "confirmation_not_found"} = complete(conn, login.id) |> json_response(404)
    stub_flash(54_321)

    assert %{"confirmation_id" => id, "mode" => "flash", "call_number" => nil} =
             begin_challenge(conn)

    assert %{"result" => "ignored"} = provider_callback(54_321, guest.phone)
    assert %{"data" => %{"status" => "pending"}} = complete(conn, id) |> json_response(202)

    assert %{"error" => "confirmation_not_found"} =
             web_conn
             |> post(~p"/client/auth/call/#{id}/confirm", %{code: "4821"})
             |> json_response(404)

    assert %{"error" => "invalid_code", "details" => %{"attempts_left" => 2}} =
             confirm_code(conn, id, "0001") |> json_response(422)

    assert %{"data" => %{"status" => "confirmed"}} =
             confirm_code(conn, id, "4821") |> json_response(200)

    assert %{"data" => %{"status" => "confirmed"}} =
             confirm_code(conn, id, "4821") |> json_response(200)

    assert %{"confirmation_id" => ^id} = begin_challenge(conn)

    assert %{"error" => "confirmation_not_found"} =
             web_conn |> post(~p"/client/auth/call/#{id}/complete") |> json_response(404)

    assert %{"data" => %{"status" => "submitted"}} = complete(conn, id) |> json_response(200)
  end

  test "a confirmation for an old phone cannot file a request", %{guest: guest, conn: conn} do
    stub_inbound(12_345, guest.phone)
    %{"confirmation_id" => id} = begin_challenge(conn)
    assert %{"result" => "success"} = provider_callback(12_345, guest.phone)
    guest |> Ecto.Changeset.change(phone: "+79990000999") |> Repo.update!()
    assert %{"error" => "confirmation_not_found"} = complete(conn, id) |> json_response(404)
    assert Repo.aggregate(AccountDeletionRequest, :count) == 0
  end

  test "a provider cannot reuse an inbound call for login and deletion", %{
    guest: guest,
    conn: conn
  } do
    stub_inbound(12_345, guest.phone)

    web_conn = build_conn() |> put_req_header("cookie", "session_id=" <> Ecto.UUID.generate())

    assert %{"data" => %{"confirmation_id" => login_id}} =
             web_conn
             |> post(~p"/client/auth/call", %{phone: guest.phone})
             |> json_response(200)

    assert %{"error" => "call_failed"} =
             conn |> post(~p"/client/mobile/account-deletion/call", %{}) |> json_response(503)

    assert %{"result" => "success"} = provider_callback(12_345, guest.phone)

    assert %{"data" => %{"status" => "confirmed"}} =
             web_conn |> post(~p"/client/auth/call/#{login_id}/complete") |> json_response(200)

    assert Repo.aggregate(AccountDeletionRequest, :count) == 0
  end

  test "expired and revoked-session proof cannot submit", %{
    guest: guest,
    conn: conn,
    app: app,
    tokens: tokens
  } do
    stub_inbound(12_345, guest.phone)
    %{"confirmation_id" => expired} = begin_challenge(conn)
    assert %{"result" => "success"} = provider_callback(12_345, guest.phone)
    past = DateTime.add(DateTime.utc_now(:second), -601, :second)

    Repo.get!(PhoneConfirmation, expired)
    |> Ecto.Changeset.change(inserted_at: past)
    |> Repo.update!()

    assert %{"error" => "confirmation_not_found"} = complete(conn, expired) |> json_response(404)

    stub_inbound(12_346, guest.phone)
    %{"confirmation_id" => id} = begin_challenge(conn)
    assert %{"result" => "success"} = provider_callback(12_346, guest.phone)
    assert {:ok, :ok} = Sessions.logout(app, tokens.refresh_token)
    assert %{"error" => "unauthorized"} = complete(conn, id) |> json_response(401)
    assert Repo.aggregate(AccountDeletionRequest, :count) == 0
  end

  defp mobile_conn(app, tokens) do
    %{build_conn() | host: "localhost"}
    |> put_req_header("x-delivest-app-id", app.app_id)
    |> put_req_header("authorization", "Bearer " <> tokens.access_token)
    |> put_req_header("x-forwarded-for", "deletion-#{System.unique_integer([:positive])}")
  end

  defp begin_challenge(conn, params \\ %{}) do
    conn
    |> post(~p"/client/mobile/account-deletion/call", params)
    |> json_response(200)
    |> Map.fetch!("data")
  end

  defp complete(conn, id), do: post(conn, ~p"/client/mobile/account-deletion/call/#{id}/complete")

  defp confirm_code(conn, id, code),
    do: post(conn, ~p"/client/mobile/account-deletion/call/#{id}/confirm", %{code: code})

  defp provider_callback(call_id, phone) do
    build_conn()
    |> get(
      "/integrations/zvonok/zvonok-token?call_id=#{call_id}&phone=#{URI.encode_www_form(phone)}"
    )
    |> json_response(200)
  end

  defp stub_inbound(call_id, phone) do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.request_path == "/manager/cabapi_external/api/v1/phones/confirm/"

      Req.Test.json(conn, %{
        "status" => "ok",
        "data" => %{
          "call_id" => call_id,
          "phone" => phone,
          "allowed_phones_for_call" => ["+78005553535"]
        }
      })
    end)
  end

  defp stub_flash(call_id) do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.request_path == "/manager/cabapi_external/api/v1/phones/flashcall/"

      Req.Test.json(conn, %{
        "status" => "ok",
        "data" => %{"call_id" => call_id, "pincode" => "4821"}
      })
    end)
  end
end
