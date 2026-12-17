defmodule Delivest.Integrations.Journal.DiagnosticFields do
  @moduledoc false

  @provider_ids %{
    "atol" => ~w(externalid uuid),
    "frontpad" => ~w(ordernumber),
    "iiko" => ~w(correlationid organizationid terminalgroupid),
    "rkeeper" => ~w(objectid),
    "yandex_delivery" => ~w(claimid externalorderid),
    "yandex_eda" => ~w(restaurantid),
    "yookassa" => ~w(paymentid refundid),
    "zvonok" => ~w(campaignid callid)
  }
  @identifiers ~w(id orderid requestid externalid)
  @containers ~w(data result order orders claim claims details error price amount object)
  @amounts ~w(amount total price value sum sale)
  @status_keys ~w(status state newstatus result statuscode creationstatus ok success)
  @statuses ~w(
    accepted cancelled canceled cancelled_with_payment cancelled_by_taxi cancelled_with_items_on_hands
    created delivered delivered_finish delivering delivery_arrived done draft error estimating
    estimating_failed failed ignored inprogress new ok paid pay_waiting pending performer_draft performer_found
    performer_lookup performer_not_found pickup_arrived pickuped preparing processing ready
    ready_for_approval ready_for_delivery_confirmation ready_for_pickup_confirmation
    ready_for_return_confirmation rejected return_arrived returned returned_finish returning
    success succeeded waiting_for_capture wait
  )
  @frontpad_commands ~w(new_order get_status get_products get_certificate get_stops)
  @frontpad_errors ~w(
    api_off busy cash_close invalid_certificate invalid_datetime invalid_hook_status
    invalid_order_id invalid_plant invalid_product_keys invalid_secret no_stops requests_limit
  )

  def enabled?(provider), do: Map.has_key?(@provider_ids, to_string(provider))

  def frontpad_error?(code), do: code in @frontpad_errors

  def select(pairs, provider) do
    provider = to_string(provider)

    Enum.flat_map(pairs, fn {key, value} ->
      case field(to_string(key), value, provider) do
        nil -> []
        safe -> [{key, safe}]
      end
    end)
  end

  defp field(key, value, "frontpad") when key in @frontpad_commands and value in ["", true],
    do: value

  defp field("error", value, "frontpad") when value in @frontpad_errors, do: value
  defp field("description", "no_stops", "frontpad"), do: "no_stops"
  defp field("warnings", value, "frontpad") when is_map(value), do: frontpad_warnings(value)

  defp field(key, value, provider) do
    key = key |> String.downcase() |> String.replace(~r/[_-]/, "")

    cond do
      key in @containers and is_map(value) and not is_struct(value) ->
        value |> select(provider) |> Map.new()

      key in @containers and is_list(value) ->
        Enum.flat_map(value, fn
          item when is_map(item) and not is_struct(item) ->
            [item |> select(provider) |> Map.new()]

          _ ->
            []
        end)

      key in @identifiers or key in Map.fetch!(@provider_ids, provider) ->
        identifier(value)

      key in @status_keys ->
        status(value)

      key in @amounts ->
        amount(value)

      key == "currency" and is_binary(value) ->
        if Regex.match?(~r/\A[A-Z]{3}\z/, value), do: value

      true ->
        nil
    end
  end

  defp identifier(value) when is_integer(value), do: value

  defp identifier(value) when is_binary(value) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]{1,80}\z/, value), do: value
  end

  defp identifier(_value), do: nil

  defp status(value) when is_boolean(value) or value in 0..999, do: value

  defp status(value) when is_binary(value) do
    if String.downcase(value) in @statuses or Regex.match?(~r/\A[0-9]{1,3}\z/, value), do: value
  end

  defp status(_value), do: nil

  defp amount(value) when is_number(value), do: value

  defp amount(value) when is_binary(value) do
    if Regex.match?(~r/\A-?[0-9]{1,12}(?:[.,][0-9]{1,4})?\z/, value), do: value
  end

  defp amount(_value), do: nil

  def frontpad_warnings(warnings) when is_map(warnings) do
    Map.new(
      for {key, value} <- warnings,
          safe = frontpad_warning(key, value),
          do: {key, safe}
    )
  end

  def frontpad_warnings(_warnings), do: nil

  defp frontpad_warning(key, value)
       when key in ["invalid_certificate", "invalid_hook_status"] and
              value not in [nil, false, 0, "0"],
       do: true

  defp frontpad_warning("invalid_datetime", value)
       when value in ~w(invalid_format too_long_period),
       do: value

  defp frontpad_warning(key, value) when key in ~w(invalid_product_keys invalid_tags) do
    value = if is_map(value), do: Map.keys(value), else: List.wrap(value)

    Enum.flat_map(value, fn
      index when is_integer(index) and index in 0..100_000 ->
        [index]

      index when is_binary(index) ->
        if Regex.match?(~r/\A[0-9]{1,5}\z/, index), do: [index], else: []

      _ ->
        []
    end)
  end

  defp frontpad_warning(_key, _value), do: nil
end
