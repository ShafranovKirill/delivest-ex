defmodule DelivestWeb.Staff.SegmentLive.Draft do
  @moduledoc false

  def rules(draft, conditions),
    do: %{
      "version" => 1,
      "match" => draft["match"],
      "conditions" => conditions
    }

  def condition(conditions, params) do
    value = String.trim(to_string(params["value"] || ""))
    metric = params["metric"]
    parsed = parse_value(metric, value)

    message =
      cond do
        value == "" ->
          "Укажите значение условия. Например, 1 заказ."

        parsed < 0 ->
          if metric in ["total_spent", "avg_check"],
            do: "Введите неотрицательную сумму в рублях с точностью до копеек.",
            else: "Введите целое неотрицательное число."

        parsed >
            if(metric in ["total_spent", "avg_check"], do: 1_000_000_000_000, else: 1_000_000) ->
          if metric in ["total_spent", "avg_check"],
            do: "Сумма слишком большая. Максимум — 10 000 000 000 ₽.",
            else: "Значение слишком большое. Максимум — 1 000 000."

        length(conditions) >= 8 ->
          "Можно добавить не больше 8 условий."

        true ->
          nil
      end

    if message do
      {:error, message}
    else
      {:ok, %{"metric" => metric, "op" => params["op"], "value" => parsed}}
    end
  end

  defp parse_value(metric, text) when metric in ["total_spent", "avg_check"] do
    case Decimal.parse(text) do
      {rubles, ""} ->
        kopecks = Decimal.mult(rubles, 100)

        if Decimal.equal?(kopecks, Decimal.round(kopecks, 0)),
          do: Decimal.to_integer(kopecks),
          else: -1

      _ ->
        -1
    end
  end

  defp parse_value(_metric, text) do
    case Integer.parse(text) do
      {number, ""} -> number
      _ -> -1
    end
  end
end
