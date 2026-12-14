defmodule Delivest.Integrations.Journal.Mask do
  alias Delivest.Integrations.Journal.DiagnosticFields

  @secrets ~w(secret password pass token authorization api_key apikey public_key private_key apilogin)
  @mask "***"
  @max_length 16_000

  def body(nil), do: nil
  def body(%_{}), do: "<structured body>"
  def body(body) when is_map(body), do: body |> value() |> encode()

  def body([{_key, _value} | _rest] = pairs),
    do:
      pairs
      |> Enum.map_join("&", fn {key, value} -> "#{key}=#{pair_value(key, value)}" end)
      |> truncate()

  def body(body) when is_list(body), do: body |> value() |> encode()

  def body(body) when is_binary(body) do
    cond do
      not String.valid?(body) -> "<#{byte_size(body)} bytes>"
      json?(body) -> body |> Jason.decode!() |> body()
      form?(body) -> mask_form(body)
      true -> "<#{byte_size(body)} bytes>"
    end
  end

  def body(_body), do: "<structured body>"

  def body(body, provider) do
    if DiagnosticFields.enabled?(provider), do: diagnostic_body(body, provider), else: body(body)
  end

  def url(url, provider \\ nil) do
    case URI.parse(url) do
      %URI{query: query} = uri when is_binary(query) ->
        query =
          query
          |> URI.query_decoder()
          |> safe_query(provider)

        URI.to_string(%{
          uri
          | query: if(query == "", do: nil, else: query),
            userinfo: nil,
            fragment: nil
        })

      uri ->
        URI.to_string(%{uri | userinfo: nil, fragment: nil})
    end
  rescue
    ArgumentError -> "<invalid URL>"
  end

  def path(path, path_params) do
    path_params
    |> Enum.filter(fn {key, _value} -> hidden?(key) end)
    |> Enum.reduce(path, fn {_key, value}, path ->
      String.replace(path, to_string(value), @mask)
    end)
  end

  def diagnostic_error(nil), do: nil

  def diagnostic_error(error)
      when error in [
             "connection refused",
             "socket closed",
             "timeout",
             "non-existing domain",
             "host is unreachable",
             "network is unreachable"
           ],
      do: error

  def diagnostic_error(_error), do: "HTTP connection failed"

  def reason({:frontpad, code} = reason) do
    if DiagnosticFields.frontpad_error?(code), do: reason, else: {:frontpad, :provider_error}
  end

  def reason({:connection_error, _message, code}) when is_atom(code),
    do: {:connection_error, code}

  def reason({:missing_external_id, id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:missing_external_id, id}
      :error -> {:missing_external_id, nil}
    end
  end

  def reason({type, status, _body}) when is_atom(type) and status in 100..599,
    do: {type, status}

  def reason({type, _detail}) when is_atom(type), do: type
  def reason({type, _status, _detail}) when is_atom(type), do: type
  def reason(type) when is_atom(type), do: type
  def reason(_reason), do: :provider_error

  defp safe_query(pairs, provider) do
    if DiagnosticFields.enabled?(provider) do
      pairs |> DiagnosticFields.select(provider) |> URI.encode_query()
    else
      pairs
      |> Enum.map(fn {key, value} -> {key, pair_value(key, value)} end)
      |> URI.encode_query()
    end
  end

  defp diagnostic_body(body, provider) when is_map(body) and not is_struct(body),
    do: body |> DiagnosticFields.select(provider) |> Map.new() |> encode()

  defp diagnostic_body([{_key, _value} | _rest] = body, provider),
    do: body |> safe_query(provider) |> truncate()

  defp diagnostic_body(body, provider) when is_list(body) do
    body
    |> Enum.flat_map(fn
      item when is_map(item) and not is_struct(item) ->
        [item |> DiagnosticFields.select(provider) |> Map.new()]

      _ ->
        []
    end)
    |> encode()
  end

  defp diagnostic_body(body, provider) when is_binary(body) do
    cond do
      not String.valid?(body) -> "<#{byte_size(body)} bytes>"
      json?(body) -> body |> Jason.decode!() |> diagnostic_body(provider)
      form?(body) -> body |> URI.query_decoder() |> safe_query(provider) |> truncate()
      Regex.match?(~r/\A<\d+ bytes>\z/, body) -> body
      true -> "<#{byte_size(body)} bytes>"
    end
  rescue
    ArgumentError -> "<#{byte_size(body)} bytes>"
  end

  defp diagnostic_body(nil, _provider), do: nil
  defp diagnostic_body(_body, _provider), do: "<structured body>"

  def secret?(key) do
    key = key |> to_string() |> String.downcase()

    key in [
      "ms",
      "code",
      "code_verifier",
      "cid",
      "clientid",
      "client_id",
      "yclid",
      "userid",
      "user_id"
    ] or
      Enum.any?(@secrets, &String.contains?(key, &1))
  end

  defp value(%{} = map) when not is_struct(map),
    do:
      Map.new(map, fn {key, value} -> {key, if(hidden?(key), do: @mask, else: value(value))} end)

  defp value(list) when is_list(list), do: Enum.map(list, &value/1)
  defp value(%_{}), do: "<structured body>"
  defp value(tuple) when is_tuple(tuple), do: "<multipart body>"
  defp value(value), do: value

  defp pair_value(key, item) do
    cond do
      hidden?(key) -> @mask
      is_binary(item) or is_number(item) or is_atom(item) -> item
      true -> "<structured body>"
    end
  end

  defp hidden?(key) do
    normalized = key |> to_string() |> String.downcase() |> String.replace(~r/[_-]/, "")

    secret?(key) or String.contains?(normalized, ~w(phone address street email postalcode)) or
      normalized in ~w(firstname lastname middlename fullname contact apartment flat doorcode)
  end

  defp form?(body) do
    not String.contains?(body, ["\r", "\n"]) and
      Regex.match?(~r/\A[^=&\s]+=[^\r\n]*(?:&[^=&\s]+=[^\r\n]*)*\z/u, body)
  end

  defp mask_form(body) do
    body
    |> URI.query_decoder()
    |> Enum.map(fn {key, item} -> {key, pair_value(key, item)} end)
    |> URI.encode_query()
    |> truncate()
  rescue
    ArgumentError -> "<#{byte_size(body)} bytes>"
  end

  defp encode(value) do
    case Jason.encode(value) do
      {:ok, json} -> truncate(json)
      {:error, _reason} -> value |> inspect() |> truncate()
    end
  end

  defp json?(body) do
    String.starts_with?(String.trim_leading(body), ["{", "["]) and
      match?({:ok, _decoded}, Jason.decode(body))
  end

  defp truncate(text), do: String.slice(text, 0, @max_length)
end
