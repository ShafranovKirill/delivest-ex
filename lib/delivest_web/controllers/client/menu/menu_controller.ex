defmodule DelivestWeb.Client.Menu.MenuController do
  use DelivestWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Delivest.Net.PublicOffers
  alias Delivest.Storefront.MenuProjection
  alias DelivestWeb.Helpers.ApiError
  alias DelivestWeb.Schemas.ErrorSchemas.ErrorResponse
  alias DelivestWeb.Schemas.MenuSchemas.MenuResponse
  alias OpenApiSpex.Schema

  operation(:index,
    summary: "Получить меню филиала",
    description:
      "Возвращает список категорий с предзагруженными товарами для филиала из кеша или БД.",
    tags: ["Menu"],
    parameters: [
      branch_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "UUID филиала",
        example: "c4a3b8e0-1234-5678-9abc-def012345678"
      ]
    ],
    responses: [
      ok: {"Меню филиала с категориями и товарами", "application/json", MenuResponse},
      bad_request: {"Ошибка получения меню", "application/json", ErrorResponse}
    ]
  )

  def index(conn, %{"branch_id" => branch_id}) do
    case PublicOffers.menu(branch_id) do
      {:ok, menu} ->
        render(conn, :index,
          menu: MenuProjection.localize(menu, requested_locale(conn)),
          prepared: true
        )

      {:error, _reason} ->
        ApiError.send_error(conn, :bad_request, :bad_request, "Failed to fetch menu")
    end
  end

  defp requested_locale(conn) do
    conn
    |> get_req_header("accept-language")
    |> List.first("")
    |> String.split(",", parts: 2)
    |> hd()
    |> String.trim()
    |> String.downcase()
    |> case do
      "ru" <> _ -> "ru"
      "en" <> _ -> "en"
      _ -> MenuProjection.normalize_locale(nil)
    end
  end
end
