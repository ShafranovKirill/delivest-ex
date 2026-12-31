defmodule DelivestWeb.Staff.ReceiptLive.PrintingPreview do
  @moduledoc "Adapts sample blocks for the layout editor preview."

  def sample_preview(_html, %{"type" => "text", "text" => text}) when is_binary(text),
    do: "<section>#{Phoenix.HTML.safe_to_string(Phoenix.HTML.html_escape(text))}</section>"

  # The document keeps its h1; the embedded editor preview already has a page h1.
  def sample_preview(html, %{"type" => "number"}) do
    html
    |> String.replace("<h1>", "<h2 class=\"receipt-preview-number\">")
    |> String.replace("</h1>", "</h2>")
  end

  def sample_preview(html, %{"type" => "qr"} = block) do
    size = round(Map.get(block, "qr_size", 35) * 3.78)
    String.replace(html, "width=130 height=130", "width=#{size} height=#{size}")
  end

  def sample_preview(html, %{"type" => "logo"} = block) do
    width = Map.get(block, "logo_width", 55)
    String.replace(html, "class=logo", "class=logo style=\"max-width:#{width}mm\"")
  end

  def sample_preview(html, _), do: html
end
