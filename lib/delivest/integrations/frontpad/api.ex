defmodule Delivest.Integrations.Frontpad.Api do
  alias Delivest.HTTP.Client
  alias Delivest.Money

  @base_url "https://app.frontpad.ru"

  def new_order(form_params) do
    "/api/index.php?new_order"
    |> Client.post(form_params, base_url: @base_url, format: :form, journal: :frontpad)
    |> decode()
    |> result()
  end

  def get_products(secret) do
    "/api/index.php?get_products"
    |> Client.post([{"secret", secret}], base_url: @base_url, format: :form, journal: :frontpad)
    |> decode()
    |> products()
  end

  def get_status(secret, external_id) do
    "/api/index.php?get_status"
    |> Client.post([{"secret", secret}, {"order_id", external_id}],
      base_url: @base_url,
      format: :form,
      journal: :frontpad
    )
    |> decode()
    |> status()
  end

  defp status({:ok, %{"result" => "success"} = body}) do
    name = nonempty_status(body["status"])

    code =
      [body["status_code"], body["code"], body["status"]]
      |> Enum.find_value(&numeric_status/1)

    if name || code do
      {:ok, %{status: name || code, code: code}}
    else
      {:error, {:unexpected_response, body}}
    end
  end

  defp status({:ok, %{"result" => "error", "error" => error}}),
    do: {:error, {:frontpad, error}}

  defp status({:ok, %{"result" => "error", "status" => "invalid_order_id"}}),
    do: {:error, {:frontpad, "invalid_order_id"}}

  defp status({:ok, body}), do: {:error, {:unexpected_response, body}}
  defp status(error), do: error

  defp nonempty_status(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      status -> status
    end
  end

  defp nonempty_status(value) when is_integer(value), do: to_string(value)
  defp nonempty_status(_value), do: nil

  defp numeric_status(value) when is_integer(value) and value >= 0, do: to_string(value)

  defp numeric_status(value) when is_binary(value) do
    value = String.trim(value)
    if value != "" and String.match?(value, ~r/^\d+$/), do: value
  end

  defp numeric_status(_value), do: nil

  def get_certificate(secret, certificate) do
    "/api/index.php?get_certificate"
    |> Client.post([{"secret", secret}, {"certificate", certificate}],
      base_url: @base_url,
      format: :form,
      journal: :frontpad
    )
    |> decode()
    |> certificate()
  end

  defp certificate({:ok, %{"result" => "success"} = body})
       when (is_map_key(body, "sale") and is_map_key(body, "amount")) or
              (is_map_key(body, "product_id") and
                 (is_map_key(body, "sale") or is_map_key(body, "amount"))),
       do: {:error, :invalid_certificate_response}

  defp certificate(
         {:ok, %{"result" => "success", "product_id" => id, "name" => name, "price" => price}}
       )
       when (is_binary(id) or is_integer(id)) and is_binary(name) do
    case certificate_price(price) do
      {:ok, value} when byte_size(name) > 0 and id != "" ->
        {:ok, %{type: :product, product_id: to_string(id), name: name, price: value}}

      _ ->
        {:error, :invalid_certificate_response}
    end
  end

  defp certificate({:ok, %{"result" => "success", "sale" => sale}})
       when is_binary(sale) or is_integer(sale),
       do: certificate_sale(to_string(sale))

  defp certificate({:ok, %{"result" => "success", "amount" => amount}}) do
    case certificate_price(amount) do
      {:ok, value} when value > 0 -> {:ok, %{type: :amount, amount: value}}
      _ -> {:error, :invalid_certificate_response}
    end
  end

  defp certificate({:ok, %{"result" => "error", "error" => error}}),
    do: {:error, {:frontpad, error}}

  defp certificate({:ok, _body}), do: {:error, :invalid_certificate_response}
  defp certificate(error), do: error

  defp certificate_sale(value) do
    case Integer.parse(value) do
      {sale, ""} when sale in 1..100 -> {:ok, %{type: :percent, sale: sale}}
      _ -> {:error, :invalid_certificate_response}
    end
  end

  defp certificate_price(value) when is_binary(value) do
    case Money.parse(value) do
      {:ok, amount} when amount >= 0 -> {:ok, amount}
      _ -> :error
    end
  end

  defp certificate_price(value) when is_integer(value) and value >= 0,
    do: {:ok, Money.from_rubles(value)}

  defp certificate_price(_value), do: :error

  def get_stops(secret) do
    "/api/index.php?get_stops"
    |> Client.post([{"secret", secret}], base_url: @base_url, format: :form, journal: :frontpad)
    |> decode()
    |> stops()
  end

  defp stops({:ok, %{"result" => "success"} = body}) do
    error = Map.get(body, "error")
    description = Map.get(body, "description")
    ids = Map.get(body, "product_id")

    cond do
      error == "no_stops" or description == "no_stops" ->
        if error in [nil, "no_stops"] and description in [nil, "no_stops"] and
             Map.get(body, "product_id", []) in [[], %{}],
           do: {:ok, []},
           else: invalid_stop_list()

      Map.has_key?(body, "error") ->
        invalid_stop_list()

      is_list(ids) or is_map(ids) ->
        entries = indexed(ids)

        if Enum.all?(entries, fn {index, id} ->
             index =~ ~r/\A[0-9]+\z/ and stop_id?(id)
           end),
           do: {:ok, Enum.map(entries, fn {_index, id} -> to_string(id) end)},
           else: invalid_stop_list()

      true ->
        invalid_stop_list()
    end
  end

  defp stops(response), do: result(response)

  defp stop_id?(id) when is_integer(id), do: id >= 0

  defp stop_id?(id) when is_binary(id),
    do:
      id != "" and String.trim(id) == id and String.printable?(id) and
        not String.match?(id, ~r/\p{Cc}/u)

  defp stop_id?(_), do: false

  defp invalid_stop_list, do: {:error, {:unexpected_response, :invalid_stop_list}}

  defp products({:ok, %{"result" => "success", "product_id" => ids} = body})
       when is_list(ids) or is_map(ids) do
    names = Map.new(indexed(body["name"]))
    prices = Map.new(indexed(body["price"]))

    {:ok,
     ids
     |> indexed()
     |> Enum.map(fn {index, external_id} ->
       %{
         external_id: to_string(external_id),
         name: names[index],
         price: parse_price(prices[index])
       }
     end)}
  end

  defp products({:ok, %{"result" => "error", "error" => "invalid_products"}}), do: {:ok, []}

  defp products({:ok, %{"result" => "success"} = body}),
    do: {:error, {:unexpected_response, body}}

  defp products(response), do: result(response)

  defp indexed(values) when is_list(values),
    do: values |> Enum.with_index(fn value, index -> {to_string(index), value} end)

  defp indexed(values) when is_map(values), do: Enum.to_list(values)
  defp indexed(_values), do: []

  defp parse_price(price) when is_number(price), do: Money.from_rubles(price)

  defp parse_price(price) when is_binary(price) do
    case Float.parse(price) do
      {value, _rest} -> Money.from_rubles(value)
      :error -> nil
    end
  end

  defp parse_price(_price), do: nil

  defp decode({:ok, body}) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, {:invalid_json, body, reason}}
    end
  end

  defp decode(response), do: response

  defp result({:ok, %{"result" => "success", "order_id" => order_id} = body}) do
    {:ok,
     %{
       external_id: to_string(order_id),
       external_number: body["order_number"] && to_string(body["order_number"]),
       warnings: body["warnings"]
     }}
  end

  defp result({:ok, %{"result" => "error", "error" => error}}), do: {:error, {:frontpad, error}}
  defp result({:ok, other}), do: {:error, {:unexpected_response, other}}
  defp result(error), do: error
end
