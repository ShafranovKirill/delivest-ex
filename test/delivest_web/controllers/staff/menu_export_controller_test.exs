defmodule DelivestWeb.Staff.MenuExportControllerTest do
  use DelivestWeb.ConnCase, async: true

  import Delivest.Factory

  alias Delivest.Relations

  setup %{conn: conn} do
    branch = insert(:branch)
    staff = insert(:staff, role: insert(:role, permissions: ["products.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    %{conn: init_test_session(conn, %{"staff_id" => staff.id}), branch: branch}
  end

  test "downloads the branch menu as a table", %{conn: conn, branch: branch} do
    insert_branch_product(branch.id,
      name: "Margherita; large",
      price: 49_050,
      external_id: "A-1"
    )

    conn = get(conn, ~p"/staff/b/#{branch.slug}/products/export")

    assert response_content_type(conn, :csv) =~ "text/csv"
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "menu-#{branch.slug}.csv"

    body = response(conn, 200)
    assert String.starts_with?(body, <<0xEF, 0xBB, 0xBF>>)
    assert body =~ "\"Margherita; large\";490,50;"
    assert body =~ ";A-1;"
  end

  test "keeps branch products but hides categories owned by another branch", %{
    conn: conn,
    branch: branch
  } do
    other_branch = insert(:branch)
    foreign = insert(:category, name: "Foreign category")
    local = insert(:category, name: "Local category")

    assert {:ok, _} =
             Relations.create_relation(
               Delivest.Repo,
               "Branch",
               other_branch.id,
               "Category",
               foreign.id
             )

    assert {:ok, _} =
             Relations.create_relation(Delivest.Repo, "Branch", branch.id, "Category", local.id)

    insert_branch_product(branch.id, name: "Foreign product", category_id: foreign.id)
    insert_branch_product(branch.id, name: "Local product", category_id: local.id)

    body = conn |> get(~p"/staff/b/#{branch.slug}/products/export") |> response(200)
    rows = body |> String.trim_leading(<<0xEF, 0xBB, 0xBF>>) |> String.split("\r\n")

    foreign_row = Enum.find(rows, &String.starts_with?(&1, "Foreign product;"))
    local_row = Enum.find(rows, &String.starts_with?(&1, "Local product;"))

    assert foreign_row |> String.split(";") |> Enum.at(4) == ""
    assert local_row |> String.split(";") |> Enum.at(4) == "Local category"
    refute body =~ "Foreign category"
  end

  test "neutralizes spreadsheet formulas in user text while preserving CSV quoting", %{
    conn: conn,
    branch: branch
  } do
    insert_branch_product(branch.id,
      name: "  =СУММ(1;2)\"",
      description: "\t@danger;пример\n+value"
    )

    body = conn |> get(~p"/staff/b/#{branch.slug}/products/export") |> response(200)
    assert body =~ "\"'  =СУММ(1;2)\"\"\""
    assert body =~ "\"'\t@danger;пример\n+value\""
  end

  test "neutralizes every formula prefix and keeps ordinary Unicode", %{
    conn: conn,
    branch: branch
  } do
    for name <- ["+SUM(1)", "-CMD", "@user", "\r\n=evil", "\u00A0=evil", "Обычный товар"] do
      insert_branch_product(branch.id, name: name)
    end

    body = conn |> get(~p"/staff/b/#{branch.slug}/products/export") |> response(200)
    assert body =~ "'+SUM(1)"
    assert body =~ "'-CMD"
    assert body =~ "'@user"
    assert body =~ "'\r\n=evil"
    assert body =~ "'\u00A0=evil"
    assert body =~ "Обычный товар"
  end

  test "is closed without the products permission", %{conn: conn, branch: branch} do
    staff = insert(:staff, role: insert(:role, permissions: ["orders.read"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = conn |> recycle() |> init_test_session(%{"staff_id" => staff.id})

    assert conn |> get(~p"/staff/b/#{branch.slug}/products/export") |> response(404)
  end
end
