defmodule Delivest.Oms.CartOwnership do
  @moduledoc false

  import Ecto.Query

  alias Delivest.Identity.Branch
  alias Delivest.Oms.Cart
  alias Delivest.Repo

  def catalog_generation(nil),
    do: {nil, Repo.one(from(e in "storefront_epoch", select: field(e, :epoch)))}

  def catalog_generation(branch_id) do
    Repo.one(
      from(b in Branch,
        where: b.id == ^branch_id,
        select: {b.catalog_version, fragment("(SELECT epoch FROM storefront_epoch)")}
      )
    ) || catalog_generation(nil)
  end

  def lookup(opts) do
    session_id = Keyword.get(opts, :session_id)
    staff_id = Keyword.get(opts, :staff_id)
    branch_id = Keyword.get(opts, :branch_id)

    cond do
      not is_nil(session_id) ->
        query =
          from(c in Cart,
            left_join: b in Branch,
            on: b.id == c.branch_id,
            where: c.session_id == ^session_id,
            order_by: [desc: c.updated_at, desc: c.inserted_at],
            limit: 1,
            select: {c, b.catalog_version, fragment("(SELECT epoch FROM storefront_epoch)")}
          )

        query = if branch_id, do: from(c in query, where: c.branch_id == ^branch_id), else: query
        Repo.one(query)

      not is_nil(staff_id) ->
        query =
          from(c in Cart,
            left_join: b in Branch,
            on: b.id == c.branch_id,
            where: c.staff_id == ^staff_id,
            order_by: [desc: c.inserted_at],
            limit: 1,
            select: {c, b.catalog_version, fragment("(SELECT epoch FROM storefront_epoch)")}
          )

        query = if branch_id, do: from(c in query, where: c.branch_id == ^branch_id), else: query

        Repo.one(query)

      true ->
        nil
    end
  end

  def by_scope(cart_id, scope \\ :any) do
    query =
      from(c in Cart,
        left_join: b in Branch,
        on: b.id == c.branch_id,
        where: c.id == ^cart_id,
        select: {c, b.catalog_version, fragment("(SELECT epoch FROM storefront_epoch)")}
      )

    query |> scope_session(scope) |> Repo.one()
  end

  def owned_by_session?(_cart_id, nil), do: false

  def owned_by_session?(cart_id, session_id) do
    case Ecto.UUID.cast(cart_id) do
      {:ok, uuid} ->
        Repo.exists?(from(c in Cart, where: c.id == ^uuid and c.session_id == ^session_id))

      :error ->
        false
    end
  end

  def mutate(_cart_id, {:session, nil}, _fun), do: {:error, :cart_not_found}

  def mutate(cart_id, scope, fun) do
    case Ecto.UUID.cast(cart_id) do
      {:ok, uuid} ->
        Repo.transaction(fn ->
          cart =
            Repo.one(
              scope_session(from(c in Cart, where: c.id == ^uuid, lock: "FOR UPDATE"), scope)
            )

          if is_nil(cart), do: Repo.rollback(:cart_not_found)

          case fun.(cart) do
            {:ok, value} -> value
            {:error, reason} -> Repo.rollback(reason)
          end
        end)

      :error ->
        {:error, :cart_not_found}
    end
  end

  defp scope_session(query, :any), do: query

  defp scope_session(query, {:session, session_id}),
    do: where(query, [c], c.session_id == ^session_id)
end
