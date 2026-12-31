defmodule Delivest.Net.Neighbors do
  @moduledoc "Checks a requested gap against the current ordered rows in one branch."

  def orders(rows, moving_id, above_id, below_id) do
    {moving, others} = Enum.split_with(rows, &(&1.id == moving_id))

    gaps = Enum.zip([nil | others], others ++ [nil])

    with [_] <- moving,
         {above, below} <-
           Enum.find(gaps, fn {a, b} ->
             (a && a.id) == above_id and (b && b.id) == below_id
           end),
         true <- is_nil(above) or is_number(above.order),
         true <- is_nil(below) or is_number(below.order),
         true <- is_nil(above) or is_nil(below) or above.order < below.order do
      {:ok, above && above.order, below && below.order}
    else
      _ -> {:error, :stale}
    end
  end
end
