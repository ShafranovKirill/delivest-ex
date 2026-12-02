defmodule Delivest.Mobile.Rustore do
  alias Delivest.Mobile.{Application, Device}

  @base_url "https://vkpns.rustore.ru"

  def available?(%Application{push_project_id: project_id}),
    do: is_binary(service_token(project_id))

  def send(%Device{project_id: project, push_token: token}, data) when is_map(data) do
    case service_token(project) do
      nil ->
        :unavailable

      bearer ->
        route =
          "/v1/projects/" <> URI.encode(project, &URI.char_unreserved?/1) <> "/messages:send"

        [
          url: @base_url <> route,
          headers: [{"authorization", "Bearer " <> bearer}],
          json: %{message: %{token: token, data: data}},
          redirect: false,
          retry: false,
          receive_timeout: 8_000
        ]
        |> Keyword.merge(Elixir.Application.get_env(:delivest, __MODULE__, []))
        |> Req.post()
        |> classify()
    end
  end

  defp service_token(nil), do: nil

  defp service_token(project) do
    case Elixir.Application.get_env(:delivest, :rustore_service_tokens, %{})[project] do
      value when is_binary(value) and byte_size(value) > 0 -> value
      _ -> nil
    end
  end

  defp classify({:ok, %{status: 200}}), do: :accepted

  defp classify({:ok, %{status: 404, body: %{"error" => %{"status" => status}}}})
       when status in ["NOT_FOUND", "UNREGISTERED"], do: :unregistered

  defp classify({:ok, %{status: 429}}), do: :rate_limited
  defp classify({:ok, %{status: status}}) when status in 400..499, do: :rejected
  defp classify(_), do: :unknown
end
