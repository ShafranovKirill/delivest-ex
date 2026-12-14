defmodule DelivestWeb.Staff.ReceiptLive.PrintingLayout do
  @moduledoc "Pure editing operations for the printing layout draft."
  alias Delivest.Printing.Preset

  def change_layout(layout, "add_row", _, _, _) do
    rows = layout["rows"] ++ [%{"columns" => [%{"width" => 12, "blocks" => []}]}]
    {%{layout | "rows" => rows}, nil}
  end

  def change_layout(layout, "add_column", %{"row" => r}, _, _) do
    r = parse_int(r, length(layout["rows"]))
    columns = get_in(layout, ["rows", Access.at(r), "columns"])

    if r >= 0 and is_list(columns) and length(columns) < 3 do
      count = length(columns) + 1
      width = div(12, count)

      columns =
        Enum.map(columns, &Map.put(&1, "width", width)) ++
          [%{"width" => 12 - width * (count - 1), "blocks" => []}]

      {put_in(layout, ["rows", Access.at(r), "columns"], columns), nil}
    else
      {layout, nil}
    end
  end

  def change_layout(layout, "remove_column", %{"row" => r, "column" => c}, _, _) do
    r = parse_int(r, length(layout["rows"]))
    c = parse_int(c, -1)
    columns = get_in(layout, ["rows", Access.at(r), "columns"])

    if r >= 0 and c >= 0 and is_list(columns) and length(columns) > 1 and
         match?(%{"blocks" => []}, Enum.at(columns, c)) do
      columns = List.delete_at(columns, c)
      width = div(12, length(columns))

      columns =
        Enum.with_index(columns)
        |> Enum.map(fn {col, i} ->
          Map.put(col, "width", if(i == length(columns) - 1, do: 12 - width * i, else: width))
        end)

      {put_in(layout, ["rows", Access.at(r), "columns"], columns), nil}
    else
      {layout, nil}
    end
  end

  def change_layout(layout, "add_block", %{"block" => type}, _, kind) do
    if type in available_blocks(layout, kind) do
      {layout, _} =
        if layout["rows"] == [],
          do: change_layout(layout, "add_row", %{}, nil, kind),
          else: {layout, nil}

      path = ["rows", Access.at(0), "columns", Access.at(0), "blocks"]
      blocks = get_in(layout, path)
      id = if type == "text", do: Ecto.UUID.generate(), else: type
      block = %{"id" => id, "type" => type, "align" => "left", "font_size" => 14, "width" => 12}
      {put_in(layout, path, blocks ++ [block]), {0, 0, length(blocks)}}
    else
      {layout, nil}
    end
  end

  def change_layout(layout, "remove_block", _, {r, c, b}, _) do
    path = ["rows", Access.at(r), "columns", Access.at(c), "blocks"]
    {put_in(layout, path, List.delete_at(get_in(layout, path), b)), nil}
  end

  def change_layout(layout, _, _, selected, _), do: {layout, selected}

  def block_types(layout),
    do:
      for(row <- layout["rows"], col <- row["columns"], block <- col["blocks"], do: block["type"])

  def available_blocks(layout, kind),
    do: allowed(kind) -- Enum.reject(block_types(layout), &(&1 == "text"))

  def parse_int(value, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {i, ""} -> i
      _ -> fallback
    end
  end

  def parse_int(_, fallback), do: fallback

  def reorder_blocks(layout, rows) do
    old_rows = layout["rows"]
    old_blocks = for row <- old_rows, col <- row["columns"], block <- col["blocks"], do: block

    if valid_reorder?(rows, old_rows, old_blocks) do
      blocks = Map.new(old_blocks, &{&1["id"], &1})

      updated_rows =
        old_rows
        |> Enum.with_index()
        |> Enum.map(fn {row, r} ->
          columns =
            row["columns"]
            |> Enum.with_index()
            |> Enum.map(fn {col, c} ->
              put_in(
                col["blocks"],
                Enum.map(Enum.at(Enum.at(rows, r, []), c, []), &Map.fetch!(blocks, &1))
              )
            end)

          %{row | "columns" => columns}
        end)

      {:ok, %{layout | "rows" => updated_rows}}
    else
      :error
    end
  end

  def reorder_rows(layout, order) do
    rows = layout["rows"]
    indexes = Enum.map(order, &parse_int(&1, -1))

    if Enum.sort(indexes) == Enum.to_list(0..(length(rows) - 1)) do
      {:ok, %{layout | "rows" => Enum.map(indexes, &Enum.at(rows, &1))}}
    else
      :error
    end
  end

  def valid_reorder?(rows, old_rows, old_blocks) do
    length(rows) == length(old_rows) and
      Enum.zip(rows, old_rows)
      |> Enum.all?(fn {columns, old_row} ->
        is_list(columns) and length(columns) == length(old_row["columns"]) and
          Enum.all?(columns, &(is_list(&1) and Enum.all?(&1, fn id -> is_binary(id) end)))
      end) and Enum.sort(List.flatten(rows)) == Enum.sort(Enum.map(old_blocks, & &1["id"]))
  end

  def update_block_attr(block, "align", value) when value in ["left", "center", "right"],
    do: Map.put(block, "align", value)

  def update_block_attr(block, "text", value) when is_binary(value),
    do: Map.put(block, "text", String.slice(value, 0, 1000))

  def update_block_attr(block, key, value)
      when key in ["width", "font_size", "qr_size", "logo_width"] do
    limits = %{
      "width" => 1..12,
      "font_size" => 8..40,
      "qr_size" => 10..100,
      "logo_width" => 10..150
    }

    case parse_int(value, nil) do
      number when is_integer(number) ->
        if number in limits[key], do: Map.put(block, key, number), else: block

      _ ->
        block
    end
  end

  def update_block_attr(block, _key, _value), do: block

  def layout(settings, kind) do
    preset = Map.fetch!(settings, kind)

    (Map.get(preset, :layout) || Preset.layout_for(preset.blocks || []))
    |> then(fn layout ->
      update_in(layout["rows"], fn rows ->
        Enum.map(rows, fn row ->
          update_in(row["columns"], fn columns ->
            Enum.map(columns, fn column ->
              update_in(column["blocks"], fn blocks ->
                Enum.map(blocks, &Map.put_new(&1, "id", &1["type"]))
              end)
            end)
          end)
        end)
      end)
    end)
  end

  defp allowed(:kitchen), do: Preset.kitchen_blocks()
  defp allowed(:customer), do: Preset.customer_blocks()
end
