defmodule Delivest.Integrations.Frontpad.StatusTest do
  use ExUnit.Case, async: true

  alias Delivest.Integrations.Frontpad.Api

  test "get_status sends the order ID and returns the status name and explicit numeric code" do
    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      assert conn.method == "POST"
      assert conn.query_string == "get_status"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert URI.decode_query(body) == %{"secret" => "test-secret", "order_id" => "123"}

      Req.Test.json(conn, %{"result" => "success", "status" => "Preparing", "status_code" => "4"})
    end)

    assert {:ok, %{status: "Preparing", code: "4"}} = Api.get_status("test-secret", "123")
  end

  test "numeric status supplies its own code, while a name alone does not" do
    Req.Test.stub(
      Delivest.HTTP.Client,
      &Req.Test.json(&1, %{"result" => "success", "status" => 3})
    )

    assert {:ok, %{status: "3", code: "3"}} = Api.get_status("secret", "123")

    Req.Test.stub(
      Delivest.HTTP.Client,
      &Req.Test.json(&1, %{"result" => "success", "status" => "Ready"})
    )

    assert {:ok, %{status: "Ready", code: nil}} = Api.get_status("secret", "123")
  end

  test "provider errors, malformed successes, and transport failures are not treated as statuses" do
    Req.Test.stub(
      Delivest.HTTP.Client,
      &Req.Test.json(&1, %{"result" => "error", "error" => "invalid_order"})
    )

    assert {:error, {:frontpad, "invalid_order"}} = Api.get_status("secret", "123")

    Req.Test.stub(
      Delivest.HTTP.Client,
      &Req.Test.json(&1, %{"result" => "success", "status" => "  ", "code" => "ready"})
    )

    assert {:error, {:unexpected_response, _}} = Api.get_status("secret", "123")

    Req.Test.stub(Delivest.HTTP.Client, &Req.Test.transport_error(&1, :timeout))
    assert {:error, _} = Api.get_status("secret", "123")
  end
end
