defmodule DelivestWeb.Staff.StockLive.StockPickerTest do
  use DelivestWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Delivest.Factory

  alias Delivest.{Net, Repo}
  alias Delivest.Media.File
  alias DelivestWeb.Staff.StockLive.StockFormComponent
  alias DelivestWeb.StudioLive.MediaUploadComponent

  test "late upload from a cancelled attempt cannot alter a reopened banner", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, view, _} = live(conn, ~p"/staff/b/#{branch}/stocks/new")

    send(view.pid, {StockFormComponent, {:open_upload_modal}})
    old_attempt = :sys.get_state(view.pid).socket.assigns.upload_attempt
    assert old_attempt
    view |> element("[phx-click=cancel_media_upload]") |> render_click()
    send(view.pid, {StockFormComponent, {:open_upload_modal}})
    new_attempt = :sys.get_state(view.pid).socket.assigns.upload_attempt
    assert new_attempt != old_attempt

    media_id = Ecto.UUID.generate()

    send(
      view.pid,
      {MediaUploadComponent, {:saved, old_attempt, "stock", [{:ok, %{id: media_id}}]}}
    )

    _ = :sys.get_state(view.pid)
    assert :sys.get_state(view.pid).socket.assigns.upload_attempt == new_attempt
    refute has_element?(view, "#stock-form input[name='stock[media_id]'][value='#{media_id}']")

    send(view.pid, {MediaUploadComponent, {:saved, new_attempt, "stock", [{:error, :failed}]}})
    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#media-upload-modal")
    assert :sys.get_state(view.pid).socket.assigns.upload_attempt == new_attempt
    assert render(view) =~ "Failed to upload image"

    media =
      %File{}
      |> File.changeset(%{
        bucket: "test",
        key: "stock-upload-#{Ecto.UUID.generate()}.png",
        original_name: "banner.png",
        mime_type: "image/png",
        size: 100,
        context: :stock,
        owner_id: staff.id
      })
      |> Repo.insert!()

    send(view.pid, {MediaUploadComponent, {:saved, new_attempt, "stock", [{:ok, media}]}})
    _ = :sys.get_state(view.pid)
    assert :sys.get_state(view.pid).socket.assigns.upload_attempt == nil
    refute has_element?(view, "#media-upload-modal")
    assert has_element?(view, "#stock-form input[name='stock[media_id]'][value='#{media.id}']")
  end

  test "linked product picker preserves banner draft on cancel and save", %{conn: conn} do
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    branch = insert(:branch)
    category = insert(:category)

    {:ok, _} =
      Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    product = insert_branch_product(branch.id, name: "Cola", category_id: category.id)

    media =
      %File{}
      |> File.changeset(%{
        bucket: "test",
        key: "stock-picker-#{Ecto.UUID.generate()}.png",
        original_name: "banner.png",
        mime_type: "image/png",
        size: 100,
        context: :stock,
        owner_id: staff.id
      })
      |> Repo.insert!()

    {:ok, stock} =
      Net.create_stock(staff, branch.id, %{"media_id" => media.id, "text" => "Original"})

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/stocks/#{stock.id}/edit")

    lv |> form("#stock-form", stock: %{text: "Draft banner"}) |> render_change()
    lv |> element("#stock-open-product-picker") |> render_click()
    assert has_element?(lv, "#stock-product-picker")

    lv
    |> element("#stock-product-picker button.staff-button-outline[phx-click=cancel]")
    |> render_click()

    assert has_element?(lv, ~s(#stock-form textarea[name="stock[text]"]), "Draft banner")
    refute has_element?(lv, "#stock-product-picker")

    lv |> element("#stock-open-product-picker") |> render_click()
    lv |> form("#stock-product-picker-search", search: "Cola") |> render_change()

    lv
    |> element("#stock-product-picker-product-#{product.id} input[phx-click=toggle]")
    |> render_click()

    lv |> element("#stock-product-picker button[phx-click=save]") |> render_click()

    assert has_element?(
             lv,
             ~s(#stock-form input[name="stock[product_id]"][value="#{product.id}"])
           )

    assert has_element?(lv, ~s(#stock-form input[name="stock[media_id]"][value="#{media.id}"]))

    lv |> form("#stock-form", stock: %{text: "Final banner"}) |> render_submit()
    assert Repo.reload!(stock).product_id == product.id
    assert Repo.reload!(stock).text == "Final banner"
    assert Repo.reload!(stock).media_id == media.id

    Repo.update!(Ecto.Changeset.change(product, is_active: false))
    {:ok, list, _} = live(conn, ~p"/staff/b/#{branch}/stocks")

    assert has_element?(
             list,
             "#stocks-list .staff-badge-warning",
             "Linked product is unpublished"
           )
  end

  test "banner editor keeps draft when write permission is revoked", %{conn: conn} do
    branch = insert(:branch)
    role = insert(:role, permissions: ["stocks.read", "stocks.update", "stocks.create"])
    staff = insert(:staff, role: role)
    insert(:staff_branch, staff: staff, branch: branch)

    media =
      %File{}
      |> File.changeset(%{
        bucket: "test",
        key: "stock-revoked-#{Ecto.UUID.generate()}.png",
        original_name: "banner.png",
        mime_type: "image/png",
        size: 100,
        context: :stock,
        owner_id: staff.id
      })
      |> Repo.insert!()

    {:ok, stock} =
      Net.create_stock(staff, branch.id, %{"media_id" => media.id, "text" => "Original"})

    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})

    {:ok, lv, _} = live(conn, ~p"/staff/b/#{branch}/stocks/#{stock.id}/edit")
    Repo.update!(Ecto.Changeset.change(role, permissions: ["stocks.read"]))
    lv |> form("#stock-form", stock: %{text: "Denied draft"}) |> render_submit()

    assert has_element?(lv, ~s(#stock-form textarea[name="stock[text]"]), "Denied draft")
    assert Repo.reload!(stock).text == "Original"
  end
end
