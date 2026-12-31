defmodule DelivestWeb.Staff.StaffHomeController do
  use DelivestWeb, :controller

  alias Delivest.{Couriers, Identity}
  alias Delivest.Oms.Kitchen
  alias DelivestWeb.Hooks.StaffActiveBranch
  alias DelivestWeb.KitchenAccess

  def show(conn, _params) do
    with staff_id when is_binary(staff_id) <- get_session(conn, :staff_id),
         {:ok, staff} <- Identity.get_staff(staff_id, preload: [:role, :branches]) do
      resolved = StaffActiveBranch.preferred_or_only(staff)
      path = home(staff, resolved)

      conn =
        case resolved do
          {:ok, branch} -> put_session(conn, :active_branch_id, branch.id)
          :error -> delete_session(conn, :active_branch_id)
        end

      conn =
        if Kitchen.account?(staff) and path == "/staff/branches/select" do
          case resolved do
            {:ok, branch} ->
              put_flash(conn, :error, KitchenAccess.message(branch.id))

            :error ->
              case Identity.list_branch_for_staff(staff, preload: :info) do
                [branch | _] -> put_flash(conn, :error, KitchenAccess.message(branch.id))
                [] -> conn
              end
          end
        else
          conn
        end

      redirect(conn, to: path)
    else
      _ -> redirect(conn, to: ~p"/staff/auth/login")
    end
  end

  defp home(staff, resolved) do
    case resolved do
      {:ok, branch} -> branch_home(staff, branch)
      :error -> "/staff/branches/select"
    end
  end

  def branch_home(staff, branch) do
    cond do
      Kitchen.account?(staff) and Kitchen.available?(staff, branch) ->
        ~p"/staff/b/#{branch}/kitchen"

      Kitchen.account?(staff) ->
        "/staff/branches/select"

      Couriers.account?(staff) ->
        ~p"/staff/b/#{branch}/deliveries"

      Identity.can?(staff, "branches.update") ->
        ~p"/staff/b/#{branch}/dashboard"

      Identity.can?(staff, "orders.read") ->
        ~p"/staff/b/#{branch}/orders"

      Identity.can?(staff, "products.read") ->
        ~p"/staff/b/#{branch}/products"

      Identity.can?(staff, "statistics.read") ->
        ~p"/staff/b/#{branch}/statistics"

      true ->
        "/staff/branches/select"
    end
  end
end
