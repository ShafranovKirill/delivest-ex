defmodule Delivest.Integrations.ZvonokTest do
  use Delivest.DataCase, async: false

  alias Delivest.Integrations.Zvonok
  alias Delivest.Integrations.Zvonok.Settings
  alias Delivest.Integrations.Journal

  setup do
    previous = Application.get_env(:delivest, Delivest.HTTP.Client)
    on_exit(fn -> Application.put_env(:delivest, Delivest.HTTP.Client, previous) end)
    :ok
  end

  test "the confirmation call is not retried by the HTTP client" do
    Application.put_env(:delivest, Delivest.HTTP.Client,
      req_options: [plug: {Req.Test, Delivest.HTTP.Client}, retry: :safe_transient]
    )

    counter = :counters.new(1, [])

    Req.Test.stub(Delivest.HTTP.Client, fn conn ->
      :counters.add(counter, 1, 1)
      conn |> Plug.Conn.send_resp(502, "bad gateway")
    end)

    campaign_id = Ecto.UUID.generate()
    settings = %Settings{public_key: "key", campaign_id: campaign_id}

    assert {:error, _reason} = Zvonok.Api.confirm(settings, "+79991234567")
    assert :counters.get(counter, 1) == 1

    requests =
      :zvonok
      |> Journal.list(nil)
      |> Enum.filter(fn request ->
        query = URI.parse(request.url).query || ""
        URI.decode_query(query)["campaign_id"] == campaign_id
      end)

    assert [%{direction: :out, method: "GET", status: 502}] = requests
  end
end
