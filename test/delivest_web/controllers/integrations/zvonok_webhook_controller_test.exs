defmodule DelivestWeb.Integrations.ZvonokWebhookControllerTest do
  use DelivestWeb.ConnCase, async: false

  alias Delivest.Identity.PhoneConfirmations
  alias Delivest.Integrations.Journal
  alias Delivest.Logs.{Buffer, Entry}
  alias Delivest.Repo

  @phone "+79991234567"

  test "webhook logs and journal omit request data on confirmation and refusal", %{conn: conn} do
    Delivest.Factory.insert(:zvonok_settings)

    assert {:ok, _confirmation} =
             PhoneConfirmations.create(%{
               phone: @phone,
               session_id: "audit-session",
               call_id: "audit-call-marker",
               call_number: "+78005553535"
             })

    pid = start_supervised!({Buffer, level: :info})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    for {path_token, call_id, status, result, message} <- [
          {"zvonok-token", "audit-call-marker", 200, "success", "confirmed call"},
          {"zvonok-token", "audit-unmatched-marker", 200, "ignored",
           "matched no pending sign-in"},
          {"audit-invalid-path-token", "audit-call-marker", 404, "error", "with an unknown token"}
        ] do
      query =
        URI.encode_query(%{call_id: call_id, phone: @phone, arbitrary: "audit-query-marker"})

      {response, log} =
        ExUnit.CaptureLog.with_log([level: :debug, metadata: [:request_id]], fn ->
          conn
          |> put_req_header("x-request-id", "audit-untrusted-request-id")
          |> get("/integrations/%7Avonok/#{path_token}?#{query}")
        end)

      assert %{"result" => ^result} = json_response(response, status)
      assert [request_id] = get_resp_header(response, "x-request-id")
      assert log =~ request_id
      assert log =~ "zvonok webhook #{message}"

      assert :ok = Buffer.flush()
      assert [entry] = Enum.filter(Repo.all(Entry), &(&1.metadata["request_id"] == request_id))
      assert entry.message == "zvonok webhook #{message}"

      for value <- [
            path_token,
            call_id,
            @phone,
            "audit-query-marker",
            "audit-untrusted-request-id"
          ] do
        refute log =~ value
      end

      assert [
               %{
                 direction: :in,
                 request: nil,
                 url: "/integrations/zvonok/[REDACTED]",
                 status: ^status,
                 response: journal_response
               }
               | _
             ] = Journal.list(:zvonok, nil)

      assert %{"result" => ^result} = Jason.decode!(journal_response)
    end
  end
end
