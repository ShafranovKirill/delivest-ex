defmodule DelivestWeb.Staff.StockLive.StocksTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.{Net, Repo}
  alias Delivest.Media.File

  test "banner reorder column and keyboard event preserve banner ordering", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    {:ok, first} = create_stock(staff, branch, "First")
    {:ok, second} = create_stock(staff, branch, "Second")
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/stocks")

    assert has_element?(
             view,
             "#stock-#{first.id} > td:first-child[data-column=reorder] #drag-stock-#{first.id}[data-move-event=move_stock]"
           )

    refute has_element?(view, "#stocks-list-table th", "Order")

    view
    |> element("#stocks-list")
    |> render_hook("move_stock", %{"id" => second.id, "direction" => "up"})

    assert Enum.map(Net.list_staff_stocks_for_branch(staff, branch.id), & &1.id) == [
             second.id,
             first.id
           ]
  end

  defp create_stock(staff, branch, text) do
    media =
      %File{}
      |> File.changeset(%{
        bucket: "test",
        key: "stock-order-#{Ecto.UUID.generate()}.png",
        original_name: "banner.png",
        mime_type: "image/png",
        size: 100,
        context: :stock,
        owner_id: staff.id
      })
      |> Repo.insert!()

    Net.create_stock(staff, branch.id, %{"media_id" => media.id, "text" => text})
  end
end
