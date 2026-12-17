defmodule Delivest.Integrations.Frontpad.StopsTest do
  use Delivest.DataCase, async: true

  alias Delivest.Integrations.Frontpad.Api

  defp response(body) do
    Req.Test.stub(Delivest.HTTP.Client, &Req.Test.json(&1, body))
    Api.get_stops("secret")
  end

  test "accepts both explicit empty markers and empty collections" do
    for source <- ["error", "description"], ids <- [:absent, [], %{}] do
      body = %{"result" => "success", source => "no_stops"}
      body = if ids == :absent, do: body, else: Map.put(body, "product_id", ids)
      assert {:ok, []} = response(body)
    end

    assert {:ok, []} = response(%{"result" => "success", "product_id" => []})
    assert {:ok, []} = response(%{"result" => "success", "product_id" => %{}})
  end

  test "accepts valid indexed stop IDs" do
    assert {:ok, ["101", "tea-102"]} =
             response(%{"result" => "success", "product_id" => [101, "tea-102"]})

    assert {:ok, ["101"]} =
             response(%{"result" => "success", "product_id" => %{"0" => "101"}})

    assert {:ok, ["101"]} =
             response(%{
               "result" => "success",
               "description" => "current stops",
               "product_id" => ["101"]
             })
  end

  test "rejects ambiguous, malformed and provider error responses" do
    for body <- [
          %{"result" => "success"},
          %{"result" => "success", "product_id" => nil},
          %{"result" => "success", "description" => "no_stops", "product_id" => nil},
          %{"result" => "success", "description" => "no_stops", "product_id" => ["101"]},
          %{"result" => "success", "error" => "no_stops", "description" => "other"},
          %{"result" => "success", "description" => "no_stops", "error" => "requests_limit"},
          %{"result" => "success", "product_id" => %{"bad" => "101"}},
          %{"result" => "success", "product_id" => [nil]},
          %{"result" => "success", "product_id" => ["bad\tID"]}
        ] do
      assert {:error, {:unexpected_response, :invalid_stop_list}} = response(body)
    end

    assert {:error, {:frontpad, "requests_limit"}} =
             response(%{"result" => "error", "error" => "requests_limit"})
  end
end
