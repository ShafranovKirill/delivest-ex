defmodule Delivest.Integrations.JournalTest do
  use Delivest.DataCase, async: true

  import ExUnit.CaptureLog

  alias Delivest.HTTP.Client
  alias Delivest.Integrations.Journal
  alias Delivest.Integrations.Journal.Request

  @branch_id Ecto.UUID.generate()
  @order_id Ecto.UUID.generate()

  test "an outgoing request is journaled with the scope and masked secrets" do
    Req.Test.stub(Client, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "down", "token" => "t"})
    end)

    Journal.scope([branch_id: @branch_id, order_id: @order_id], fn ->
      assert {:error, {:http_error, 500, _body}} =
               Client.post("/orders", %{secret: "s", total: 100},
                 base_url: "https://crm.test",
                 journal: :frontpad
               )
    end)

    assert [%Request{} = request] = Journal.list(:frontpad, @branch_id)
    assert request.direction == :out
    assert request.method == "POST"
    assert request.url == "https://crm.test/orders"
    assert request.status == 500
    assert request.order_id == @order_id
    assert is_integer(request.duration_ms)
    assert Jason.decode!(request.request) == %{"total" => 100}
    assert Jason.decode!(request.response) == %{}
    assert Request.failed?(request)
    assert Journal.context() == %{}
  end

  test "get params go to the url and connection errors are kept" do
    Req.Test.stub(Client, &Req.Test.transport_error(&1, :econnrefused))

    assert {:error, {:connection_error, _message, _reason}} =
             Client.get("/confirm", [public_key: "k", phone: "7999"],
               base_url: "https://zvonok.test",
               journal: :zvonok
             )

    assert [request] = Journal.list(:zvonok, nil)
    assert request.url == "https://zvonok.test/confirm"
    assert request.request == nil
    assert request.status == nil
    assert request.error == "connection refused"
  end

  test "requests without a journal provider are not recorded" do
    Req.Test.stub(Client, &Req.Test.json(&1, %{}))
    assert {:ok, _body} = Client.get("/", [], base_url: "https://any.test")
    assert Repo.aggregate(Request, :count) == 0
  end

  test "the Frontpad stop-list operation remains identifiable without its secret" do
    Req.Test.stub(Client, &Req.Test.json(&1, %{"result" => "success", "error" => "no_stops"}))
    assert {:ok, []} = Delivest.Integrations.Frontpad.Api.get_stops("private-stop-secret")
    assert [row] = Journal.list(:frontpad, nil)
    assert row.url =~ "?get_stops"
    assert Jason.decode!(row.response)["error"] == "no_stops"
    refute inspect(row) =~ "private-stop-secret"
  end

  test "Frontpad stop diagnostics retain only the explicit marker source" do
    for source <- ["description", "error"] do
      Req.Test.stub(Client, fn conn ->
        Req.Test.json(conn, %{
          "result" => "success",
          source => "no_stops",
          "message" => "private-response-marker"
        })
      end)

      assert {:ok, []} = Delivest.Integrations.Frontpad.Api.get_stops("private-stop-secret")
      [row | _] = Journal.list(:frontpad, nil)
      diagnostics = Jason.decode!(row.response)
      assert diagnostics[source] == "no_stops"
      refute inspect(row) =~ "private-response-marker"
    end

    Req.Test.stub(Client, &Req.Test.json(&1, %{"description" => "private-description"}))

    assert {:error, {:unexpected_response, _}} =
             Delivest.Integrations.Frontpad.Api.get_stops("private-stop-secret")

    [row | _] = Journal.list(:frontpad, nil)
    refute inspect(row) =~ "private-description"
  end

  test "a Zvonok phone reaches the transport but stays out of log and journal URLs" do
    phone = "79990002181"

    Req.Test.stub(Client, fn conn ->
      assert URI.decode_query(conn.query_string)["phone"] == phone
      Req.Test.transport_error(conn, :econnrefused)
    end)

    log =
      capture_log([level: :info], fn ->
        assert {:error, {:connection_error, "connection refused", :econnrefused}} =
                 Client.get("/confirm", [phone: phone, campaign_id: "campaign-18"],
                   base_url: "https://zvonok.test",
                   journal: :zvonok,
                   retry: false
                 )
      end)

    assert [row] = Journal.list(:zvonok, nil)
    refute log =~ phone
    refute row.url =~ phone
    assert row.url =~ "campaign-18"
    assert row.error == "connection refused"
  end

  test "Frontpad form and response retain technical data in the journal through failure and retry" do
    phone = "79990002182"
    address = "private-street-marker"
    name = "private-name-marker"

    attrs = [
      {"phone", phone},
      {"street", address},
      {"client", name},
      {"order_id", "order-17"},
      {"total", "150.00"}
    ]

    handler = fn status ->
      fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert URI.decode_query(body) == Map.new(attrs)

        conn
        |> Plug.Conn.put_status(status)
        |> Req.Test.json(%{
          "result" => if(status == 200, do: "success", else: "error"),
          "order_id" => "order-17",
          "message" => "#{phone} #{address}",
          "data" => %{
            "status_code" => 3,
            "recipient" => %{"name" => name},
            "unexpected" => %{"unrecognised" => [address, phone]}
          }
        })
      end
    end

    log =
      capture_log([level: :info], fn ->
        for status <- [500, 200] do
          Req.Test.stub(Client, handler.(status))

          result =
            Journal.scope([order_id: @order_id], fn ->
              Client.post("/api/index.php?new_order", attrs,
                base_url: "https://crm.test",
                format: :form,
                journal: :frontpad,
                retry: false
              )
            end)

          case status do
            500 -> assert {:error, {:http_error, 500, %{"message" => _}}} = result
            200 -> assert {:ok, %{"message" => _}} = result
          end
        end
      end)

    assert [%{status: 200} = second, %{status: 500} = first] = Journal.list(:frontpad, nil)

    for row <- [first, second] do
      assert row.order_id == @order_id
      assert row.url =~ "new_order"
      assert URI.decode_query(row.request) == %{"order_id" => "order-17", "total" => "150.00"}
      assert Jason.decode!(row.response)["order_id"] == "order-17"
      assert Jason.decode!(row.response)["data"] == %{"status_code" => 3}
    end

    diagnostics = log <> inspect([first, second])
    assert log =~ "[500]"
    assert log =~ "order-17"

    for marker <- [phone, address, name], do: refute(diagnostics =~ marker)
  end

  test "OAuth and Measurement Protocol credentials never enter the persistent journal" do
    Req.Test.stub(Client, fn conn ->
      Req.Test.json(conn, %{
        "measurement_tokens" => ["issued-measurement-secret"],
        "access_token" => "issued-access-secret",
        "expires_in" => 3600
      })
    end)

    assert {:ok, %{"access_token" => "issued-access-secret"}} =
             Client.post(
               "/token?ms=query-secret",
               [
                 {"client_secret", "client-secret"},
                 {"refresh_token", "refresh-secret"}
               ],
               base_url: "https://oauth.test",
               format: :form,
               journal: :yandex_ads
             )

    assert [request] = Journal.list(:yandex_ads, nil)
    persisted = inspect(Map.take(request, [:url, :request, :response, :error]))

    for secret <- [
          "query-secret",
          "client-secret",
          "refresh-secret",
          "issued-measurement-secret",
          "issued-access-secret"
        ] do
      refute persisted =~ secret
    end

    assert Jason.decode!(request.response)["expires_in"] == 3600
  end

  test "failed filter and pruning" do
    {:ok, ok} =
      Journal.record(%{provider: :iiko, direction: :out, method: :get, url: "/", status: 200})

    {:ok, _bad} =
      Journal.record(%{provider: :iiko, direction: :out, method: :get, url: "/", status: 401})

    assert [%{status: 401}] = Journal.list(:iiko, nil, failed: true)

    old = DateTime.add(DateTime.utc_now(), -10, :day)
    Repo.update_all(from(r in Request, where: r.id == ^ok.id), set: [inserted_at: old])

    assert Journal.prune(7) == 1
    assert [%{status: 401}] = Journal.list(:iiko, nil)
  end
end
