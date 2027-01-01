defmodule Delivest.Net.Catalogs do
  import Ecto.Query

  alias Delivest.Identity.Branch
  alias Delivest.Net
  alias Delivest.Net.{MenuView, ModifierGroup, Product, ProductModifierGroup}
  alias Delivest.{Relations, Repo}
  alias Delivest.Audit

  @doc false
  def audit_transaction(fun, actor, action, opts \\ []) when is_function(fun, 0) do
    Repo.transaction(fn ->
      case fun.() do
        {:ok, subject} ->
          case Audit.record(actor, action, subject, Keyword.put(opts, :publish, false)) do
            {:ok, event} ->
              Repo.after_commit(
                {:audit_event, event.id},
                event,
                fn _, latest -> latest end,
                &Audit.publish/1
              )

              subject

            {:error, reason} ->
              Repo.rollback(reason)
          end

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  def clear_menu_cache(branch_id), do: catalog_changed(branch_id)

  def catalog_changed(branch_id) do
    bump_versions([branch_id])
    invalidate_menu_cache(branch_id)
  end

  def invalidate_menu_cache(branch_id), do: invalidate_menu_caches([branch_id])

  def invalidate_menu_caches([]), do: :ok

  def invalidate_menu_caches(branch_ids) do
    if Repo.in_transaction?() do
      Repo.after_commit(
        :menu_invalidation,
        MapSet.new(branch_ids),
        &MapSet.union/2,
        &flush_menu_invalidations/1
      )
    else
      branch_ids |> MapSet.new() |> flush_menu_invalidations()
    end
  end

  @doc false
  def flush_menu_invalidations(scope) do
    Delivest.MenuCache.evict(scope)
    Enum.each(MapSet.delete(scope, :all), &broadcast_changed/1)
    :ok
  end

  def lock_modifier_groups([]), do: :ok

  def lock_modifier_groups(group_ids) do
    Repo.all(
      from(g in ModifierGroup,
        where: g.id in ^group_ids,
        order_by: g.id,
        select: g.id,
        lock: "FOR UPDATE"
      )
    )

    :ok
  end

  def branches_using_modifier_groups([]), do: []

  def branches_using_modifier_groups(group_ids) do
    Repo.all(
      from(r in subquery(Relations.edges("Product")),
        join: link in ProductModifierGroup,
        on: r.to_id == link.product_id,
        where: link.group_id in ^group_ids,
        distinct: true,
        select: r.from_id
      )
    )
  end

  # Tag edits collect affected branches before changing metadata or removing
  # assignments. Product writes can run together but must wait for that edit.
  def lock_tag_membership(:edit) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "catalog_tag_membership"
    ])

    :ok
  end

  def lock_tag_membership(:assign) do
    Repo.query!("SELECT pg_advisory_xact_lock_shared(hashtextextended($1, 0))", [
      "catalog_tag_membership"
    ])

    :ok
  end

  def branches_using_tag(nil), do: []

  def branches_using_tag(tag_id) do
    Repo.all(
      from(r in subquery(Relations.edges("Product")),
        join: p in Product,
        on: r.to_id == p.id,
        where: ^tag_id in p.tags,
        distinct: true,
        select: r.from_id
      )
    )
  end

  def write_scoped(branches, write) do
    result =
      Repo.transaction(fn ->
        branch_ids = branches.()

        case write.() do
          {:ok, value} ->
            bump_versions(branch_ids)
            {value, branch_ids}

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)

    with {:ok, {value, branch_ids}} <- result do
      invalidate_menu_caches(branch_ids)
      {:ok, value}
    end
  end

  def clear_all_menu_cache do
    bump_all_versions()
    invalidate_all_menu_cache()
  end

  def invalidate_all_menu_cache do
    invalidate_menu_caches([:all | Repo.all(from b in Branch, select: b.id)])
  end

  defp broadcast_changed(branch_id) do
    Application.fetch_env!(:delivest, :catalog_channels).menu_changed(branch_id)
    Phoenix.PubSub.broadcast(Delivest.PubSub, "branch_products:#{branch_id}", :catalog_changed)
  end

  def lock_branches(ids) do
    Repo.all(
      from b in Branch,
        where: b.id in ^ids and is_nil(b.deleted_at),
        order_by: b.id,
        select: b.id,
        lock: "FOR NO KEY UPDATE"
    )
  end

  def bump_versions([]), do: :ok

  def bump_versions(branch_ids) do
    Repo.update_all(from(b in Branch, where: b.id in ^branch_ids), inc: [catalog_version: 1])
    :ok
  end

  def bump_all_versions do
    Repo.update_all(Branch, inc: [catalog_version: 1])
    :ok
  end

  def catalog_version(branch_id) do
    Repo.one(from b in Branch, where: b.id == ^branch_id, select: b.catalog_version)
  end

  def base_menu(branch_id) do
    branch_id
    |> Net.list_category_for_branch(preload: [products: :media])
    |> MenuView.build(Delivest.Net.ProductTags.menu_tags())
  end
end
