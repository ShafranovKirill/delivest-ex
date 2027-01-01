defmodule Delivest.Net.Catalogs do
  import Ecto.Query

  alias Delivest.Identity.Branch
  alias Delivest.Integrations.Channels
  alias Delivest.Net
  alias Delivest.Net.{MenuView, ModifierGroup, Product, ProductModifierGroup}
  alias Delivest.{Relations, Repo}
  alias Delivest.Popular.Read, as: PopularRead
  alias Delivest.Audit

  @popular_category_id "00000000-0000-4000-8000-000000000001"

  @cache :menu_cache
  @ttl :timer.hours(1)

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

  def get_menu_for_branch(branch_id) do
    case Ecto.UUID.cast(branch_id) do
      {:ok, uuid} -> fetch(uuid)
      :error -> {:error, :invalid_branch_id}
    end
  end

  def get_menu_uncached_for_branch(branch_id) do
    case Ecto.UUID.cast(branch_id) do
      {:ok, uuid} -> {:ok, build(uuid)}
      :error -> {:error, :invalid_branch_id}
    end
  end

  def clear_menu_cache(branch_id) do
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
    safe_cache(fn ->
      with {:ok, keys} <- Cachex.keys(@cache) do
        Enum.each(keys, fn
          {:branch_catalog, branch_id, _} = key ->
            if MapSet.member?(scope, branch_id), do: Cachex.del(@cache, key)

          _ ->
            :ok
        end)
      end
    end)

    Enum.each(scope, &broadcast_changed/1)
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
    safe_cache(fn -> Cachex.clear(@cache) end)

    Repo.all(from b in Branch, select: b.id)
    |> Enum.each(&broadcast_changed/1)

    :ok
  end

  defp broadcast_changed(branch_id) do
    Channels.menu_changed(branch_id)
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

  defp fetch(branch_id) do
    version = Repo.one(from b in Branch, where: b.id == ^branch_id, select: b.catalog_version)
    key = {:branch_catalog, branch_id, version}

    case safe_cache(fn ->
           Cachex.fetch(@cache, key, fn _ -> {:commit, build(branch_id), expire: @ttl} end)
         end) do
      {:ok, menu} -> {:ok, menu}
      {:commit, menu} -> {:ok, menu}
      _ -> {:ok, build(branch_id)}
    end
  end

  defp safe_cache(fun) do
    fun.()
  catch
    :exit, _reason -> {:error, :cache_unavailable}
  end

  defp build(branch_id) do
    menu =
      branch_id
      |> Net.list_category_for_branch(preload: [products: :media])
      |> MenuView.build(Delivest.Net.ProductTags.menu_tags())

    settings = PopularRead.get_settings(branch_id)
    ids = if settings.mode == :off, do: [], else: popular_ids(settings, branch_id)
    selected = MapSet.new(ids)

    menu =
      Enum.map(menu, fn category ->
        Map.update!(category, :products, fn products ->
          Enum.map(
            products,
            &Map.put(&1, :popular, settings.show_in_cart and MapSet.member?(selected, &1.id))
          )
        end)
      end)

    if settings.show_in_menu and ids != [] do
      by_id = menu |> Enum.flat_map(& &1.products) |> Map.new(&{&1.id, &1})
      products = ids |> Enum.map(&Map.get(by_id, &1)) |> Enum.reject(&is_nil/1)

      if products == [] do
        menu
      else
        [
          %{
            id: @popular_category_id,
            name: "Popular",
            order: -1.0,
            is_active: true,
            products: products
          }
          | menu
        ]
      end
    else
      menu
    end
  end

  defp popular_ids(%{mode: :manual}, branch_id), do: PopularRead.list_product_ids(branch_id)
  defp popular_ids(%{mode: :auto, auto_product_ids: ids}, _branch_id), do: ids
end
