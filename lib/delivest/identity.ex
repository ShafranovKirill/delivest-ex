defmodule Delivest.Identity do
  import Ecto.Query, only: [from: 2]

  alias Delivest.Repo
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Identity.Branch

  @doc "Read-only branch presentation records for snapshot storage auditing."
  def snapshot_audit_branch_info, do: Repo.all(BranchInfo)

  alias Delivest.Identity.{
    Staffs,
    Staff,
    Roles,
    Access,
    Branches,
    Customers,
    Delegation
  }

  defdelegate list_staff(staff, params \\ %{}, opts \\ []), to: Staffs
  defdelegate create_staff(staff, attrs), to: Staffs
  defdelegate update_staff(staff, updatable_staff, attrs), to: Staffs
  defdelegate change_password(staff, updatable_staff, attrs), to: Staffs
  defdelegate get_staff(id, opts \\ []), to: Staffs
  defdelegate save_last_selected_branch(staff, branch), to: Staffs

  @doc "Reloads the current staff permissions and branch grants for a write action."
  defdelegate fresh_staff(id), to: Access

  defdelegate authorize_scopes(actor, required, phase), to: Access

  @doc "Check current write permissions for one branch without loading unrelated grants."
  def authorize_fresh(actor, permission, branch_id),
    do: Access.authorize_fresh(actor, permission, branch_id)

  @doc "Lock ownership branches inside the caller's transaction."
  def ownership_lock_branches(repo, ids, allow_archived) do
    rows =
      repo.all(
        from(b in Branch,
          where: b.id in ^ids,
          order_by: b.id,
          select: {b.id, b.deleted_at},
          lock: "FOR NO KEY UPDATE"
        )
      )

    if length(rows) == length(ids) and
         (allow_archived or Enum.all?(rows, &match?({_, nil}, &1))),
       do: :ok,
       else: {:error, :forbidden}
  end

  @doc "Reload staff grants and authorize every owner while the rows are locked."
  def ownership_authorize(repo, %Staff{id: id}, pair_type, owners, branch_id, creator),
    do: ownership_authorize(repo, id, pair_type, owners, branch_id, creator)

  def ownership_authorize(repo, staff_id, pair_type, owners, branch_id, creator)
      when is_binary(staff_id) do
    staff =
      case Ecto.UUID.cast(staff_id) do
        {:ok, id} ->
          repo.one(from(s in Staff, where: s.id == ^id and is_nil(s.deleted_at)))
          |> case do
            nil -> nil
            row -> repo.preload(row, [:role, :branches])
          end

        _ ->
          nil
      end

    permission =
      case pair_type do
        :category -> "categories.update"
        :product -> "products.update"
        :stock -> "stocks.update"
      end

    ids = Enum.uniq([branch_id | owners])

    cond do
      is_reference(creator) ->
        create_permission = String.replace_suffix(permission, ".update", ".create")
        authorize(staff, create_permission, branch_id)

      owners == [] and not can?(staff, "admin") ->
        {:error, :forbidden}

      Enum.all?(ids, &(authorize(staff, permission, &1) == :ok)) ->
        :ok

      true ->
        {:error, :forbidden}
    end
  end

  def ownership_authorize(_, _, _, _, _, _), do: {:error, :forbidden}

  defdelegate get_staff_by_login(login), to: Staffs
  defdelegate soft_delete_staff(staff, removable_staff), to: Staffs
  defdelegate authenticate(login, password), to: Staffs
  defdelegate login_regex, to: Staff
  defdelegate password_regex, to: Staff

  defdelegate list_branch_for_staff(staff, opts \\ []), to: Branches
  defdelegate list_branches(opts \\ []), to: Branches
  defdelegate list_franchise_branches(opts \\ []), to: Branches
  defdelegate get_branch(id, opts \\ []), to: Branches
  @doc "Ensures branch info is available to the staff form."
  def prepare_branch_form(%Branch{} = branch), do: Repo.preload(branch, :info)

  @doc "Prepares branch information for staff navigation and marketing controls."
  def prepare_branch_navigation(branches), do: Repo.preload(branches, :info)

  @doc "Prepares a staff account after a form save."
  def prepare_staff_account(staff), do: Repo.preload(staff, [:role, :branches])

  @doc "Reloads a nondeleted branch and its info after checking current staff grants."
  def reload_branch_for_staff(staff, branch_id),
    do: Branches.reload_branch_for_staff(staff, branch_id)

  defdelegate get_branch_by_slug(slug, opts \\ []), to: Branches
  defdelegate update_branch(staff, branch, branch_attrs, info_attrs), to: Branches
  defdelegate update_branch(staff, branch, branch_attrs, info_attrs, opts), to: Branches
  defdelegate update_integrations(staff, branch, info_attrs), to: Branches
  defdelegate update_couriers(staff, branch, attrs), to: Branches
  defdelegate update_payments(staff, branch, attrs), to: Branches
  defdelegate update_loyalty(staff, branch, attrs), to: Branches
  defdelegate update_intake(staff, branch, attrs_for_info), to: Branches

  defdelegate update_intake_many(staff, branch, selected_ids, action, attrs_for_info),
    to: Branches

  defdelegate update_timing(
                staff,
                branch,
                timing_attrs,
                fixed_minutes,
                permission,
                baseline_current?,
                validate
              ),
              to: Branches

  defdelegate get_branch_by_board_token(token), to: Branches
  defdelegate reset_board_token(staff, branch), to: Branches
  defdelegate set_special_day(staff, branch, date, attrs), to: Branches
  defdelegate set_special_day_many(staff, branch, selected_ids, date, attrs), to: Branches
  defdelegate remove_special_day(staff, branch, date), to: Branches
  defdelegate create_branch(staff, branch_attrs, info_attrs), to: Branches
  defdelegate soft_delete_branch(staff, branch), to: Branches
  defdelegate soft_delete_branch(staff, branch, confirmation), to: Branches

  defdelegate list_clients(staff, params \\ %{}), to: Customers
  defdelegate get_client(staff, id), to: Customers
  defdelegate get_or_create_client_by_phone(phone, attrs \\ %{}), to: Customers
  defdelegate create_client(attrs, actor \\ :system), to: Customers
  defdelegate update_client(staff, client, attrs), to: Customers
  defdelegate soft_delete_client(staff, client), to: Customers
  defdelegate get_clients_map(ids), to: Customers
  defdelegate search_clients(staff, query, limit \\ 10), to: Customers
  defdelegate get_client_ids_by_search(query), to: Customers
  defdelegate resolve_client(attrs, opts \\ []), to: Customers
  defdelegate client_blocked?(client_id), to: Customers
  defdelegate get_active_client_by_phone(phone), to: Customers

  defdelegate start_client_auth(phone, session_id), to: Customers
  defdelegate confirm_client_call(call_id, phone), to: Customers
  defdelegate confirm_client_code(confirmation_id, session_id, code), to: Customers
  defdelegate complete_client_auth(confirmation_id, session_id), to: Customers
  defdelegate fetch_authenticated_client(client_id), to: Customers
  defdelegate client_auth_enabled?, to: Customers

  defdelegate list_client_addresses(client_id), to: Customers
  defdelegate get_client_address(client_id, id), to: Customers
  defdelegate create_client_address(client_id, attrs), to: Customers
  defdelegate update_client_address(address, attrs), to: Customers
  defdelegate delete_client_address(address), to: Customers
  defdelegate remember_client_address(client_id, attrs), to: Customers
  defdelegate account_deletion_status(session), to: Customers
  defdelegate start_account_deletion(session, client), to: Customers
  defdelegate confirm_account_deletion_code(session, id, code), to: Customers
  defdelegate complete_account_deletion(session, id), to: Customers
  defdelegate client_confirmation_expires_in(confirmation), to: Customers

  defdelegate phone_regex(), to: BranchInfo

  defdelegate can?(staff, permission), to: Access
  defdelegate can_view_franchise?(staff), to: Access
  defdelegate can_any?(staff, permissions), to: Access
  defdelegate scope_by_branch(query, staff, permission), to: Access
  defdelegate has_branch_access?(staff, branch_id), to: Access
  defdelegate authorize(staff, permission, branch_id), to: Access

  defdelegate list_all_roles(user), to: Roles
  defdelegate list_assignable_roles(user), to: Roles
  defdelegate manages_staff?(actor, target), to: Delegation, as: :staff?
  defdelegate manages_role?(actor, role), to: Delegation, as: :role?
  defdelegate grants_permissions?(actor, permissions), to: Delegation, as: :grants?
  defdelegate admin_role?(role), to: Delegation
  defdelegate admin_staff?(staff), to: Delegation
  defdelegate get_role(user, id), to: Roles
  defdelegate get_role_by_name(name), to: Roles
  defdelegate create_role(user, attrs), to: Roles
  defdelegate update_role(user, role, attrs), to: Roles
  defdelegate delete_role(user, role), to: Roles
end
