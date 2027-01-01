defmodule Delivest.Identity.Access do
  @moduledoc "Current staff grants and permissions for organizational actions."

  import Ecto.Query

  alias Delivest.Identity.{Acl, Branch, Staff, StaffBranch}
  alias Delivest.Repo

  def fresh_staff(%Staff{id: id}), do: fresh_staff(id)

  def fresh_staff(id) when is_binary(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Staff{} = staff <-
           Repo.one(from(s in Staff, where: s.id == ^id and is_nil(s.deleted_at))) do
      Repo.preload(staff, [:role, :branches])
    else
      _ -> nil
    end
  end

  def fresh_staff(_), do: nil

  defdelegate can?(staff, permission), to: Acl
  defdelegate can_view_franchise?(staff), to: Acl
  defdelegate can_any?(staff, permissions), to: Acl
  defdelegate scope_by_branch(query, staff, permission), to: Acl
  defdelegate has_branch_access?(staff, branch_id), to: Acl
  defdelegate authorize(staff, permission, branch_id), to: Acl

  @doc "Check one branch with a single current permission and grant read."
  def authorize_fresh(actor, permission, branch_id) do
    id = if match?(%Staff{}, actor), do: actor.id, else: actor

    with true <- is_binary(permission) and permission != "",
         {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, branch_id} <- Ecto.UUID.cast(branch_id),
         {permissions, assigned} <-
           Repo.one(
             from(s in Staff,
               join: role in assoc(s, :role),
               join: branch in Branch,
               on: branch.id == ^branch_id and is_nil(branch.deleted_at),
               left_join: grant in StaffBranch,
               on: grant.staff_id == s.id and grant.branch_id == branch.id,
               where: s.id == ^id and is_nil(s.deleted_at),
               select: {role.permissions, grant.branch_id}
             )
           ),
         true <-
           is_list(permissions) and
             ("admin" in permissions or
                (permission in permissions and not is_nil(assigned))) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  @doc "Authorize every active branch in a nonempty scope using current grants."
  def authorize_all(actor, permission, ids, phase \\ :fresh)

  def authorize_all(actor, permission, ids, phase)
      when phase in [:fresh, :after_lock] and is_binary(permission) and is_list(ids) do
    with {:ok, [{_, normalized} = scope]} <- normalize_scopes([{permission, ids}]) do
      case normalized do
        [id] ->
          with :ok <- authorize_fresh(actor, permission, id) do
            {:ok, [id]}
          end

        _ ->
          case authorize_scopes_normalized(actor, [scope]) do
            {:ok, _staff} -> {:ok, normalized}
            error -> error
          end
      end
    end
  end

  def authorize_all(_, _, _, _), do: {:error, :forbidden}

  @doc "Authorize several permission and branch scopes from one current staff read."
  def authorize_scopes(actor, required, phase \\ :fresh)

  def authorize_scopes(actor, required, phase)
      when phase in [:fresh, :after_lock] and is_list(required) and required != [] do
    with {:ok, scopes} <- normalize_scopes(required),
         {:ok, staff} <- authorize_scopes_normalized(actor, scopes) do
      {:ok, staff}
    else
      _ -> {:error, :forbidden}
    end
  end

  def authorize_scopes(_, _, _), do: {:error, :forbidden}

  defp authorize_scopes_normalized(actor, scopes) do
    with %Staff{} = staff <- fresh_staff(actor),
         true <- not is_nil(staff.role),
         true <- Enum.all?(scopes, fn {permission, _} -> Acl.can?(staff, permission) end),
         :ok <- authorize_branches(staff, scopes) do
      {:ok, staff}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp normalize_scopes(required) do
    scopes = Enum.map(required, &normalize_scope/1)

    if :invalid in scopes, do: {:error, :forbidden}, else: {:ok, scopes}
  end

  defp normalize_scope({permission, ids})
       when is_binary(permission) and permission != "" and is_list(ids) and ids != [] do
    case Enum.reduce_while(ids, [], &cast_id/2) do
      :invalid -> :invalid
      normalized -> {permission, normalized |> Enum.reverse() |> Enum.uniq()}
    end
  end

  defp normalize_scope(_), do: :invalid

  defp cast_id(id, acc) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:cont, [uuid | acc]}
      _ -> {:halt, :invalid}
    end
  end

  defp authorize_branches(staff, scopes) do
    ids = scopes |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq()

    active_ids =
      Repo.all(from(b in Branch, where: b.id in ^ids and is_nil(b.deleted_at), select: b.id))
      |> MapSet.new()

    granted_ids = MapSet.new(Enum.map(staff.branches, & &1.id))
    admin? = Acl.can?(staff, "admin")

    if Enum.all?(ids, fn id ->
         MapSet.member?(active_ids, id) and (admin? or MapSet.member?(granted_ids, id))
       end),
       do: :ok,
       else: {:error, :forbidden}
  end
end
