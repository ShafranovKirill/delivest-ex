defmodule Delivest.Net.ProductOperations do
  @moduledoc "Preview and atomically apply local catalog workbook rows and branch copies."
  require Logger
  import Ecto.Query
  alias Delivest.{Audit, Features, Identity, Money, Relations, Repo}

  alias Delivest.Net.{
    Category,
    Catalogs,
    ModifierGroup,
    Modifiers,
    Product,
    ProductModifierGroup,
    ProductOperationMapping,
    ProductWorkbook,
    SharedOwnership
  }

  alias Delivest.Media.File, as: MediaFile

  @fields ~w(name description quantity weight measure_unit is_active calories proteins fats carbohydrates excise vat tags suggested stars_price stars_reward category_id media_id)
  @int_fields ~w(quantity weight stars_price stars_reward)
  @float_fields ~w(calories proteins fats carbohydrates)
  @bool_fields ~w(is_active suggested)

  def export(staff, branch_id) do
    staff = Identity.fresh_staff(staff)

    with :ok <- Identity.authorize(staff, "products.read", branch_id) do
      rows =
        Product
        |> where(
          [p],
          p.id in subquery(Relations.branch_targets_query("Product", [branch_id])) and
            is_nil(p.deleted_at)
        )
        |> order_by([p], asc: p.name)
        |> Repo.all()

      with :ok <- validate_export_categories(rows, branch_id) do
        lookup = product_lookup(Enum.map(rows, & &1.id))
        ProductWorkbook.encode(Enum.map(rows, &export_row(&1, lookup)))
      end
    end
  end

  def copy_preview(staff, selection, source_id, target_id) do
    staff = Identity.fresh_staff(staff)

    with :ok <- Identity.authorize(staff, "products.read", source_id),
         :ok <- Identity.authorize(staff, "products.create", target_id),
         :ok <- target_menu_guard(target_id),
         :ok <- different(source_id, target_id) do
      if selection != :all and
           (not is_list(selection) or
              not Enum.all?(selection, &(Relations.uuid(&1) == {:ok, &1}))) do
        {:error, :forbidden}
      else
        query =
          from p in Product,
            where: p.id in subquery(Relations.branch_targets_query("Product", [source_id])),
            order_by: [asc: p.name]

        query =
          if selection == :all,
            do: where(query, [p], is_nil(p.deleted_at)),
            else: where(query, [p], p.id in ^selection)

        selected = Repo.all(query)

        if selection != :all and MapSet.new(selected, & &1.id) != MapSet.new(selection) do
          {:error, :forbidden}
        else
          products = Enum.reject(selected, & &1.deleted_at)

          with :ok <- validate_export_categories(products, source_id) do
            lookup = product_lookup(Enum.map(products, & &1.id))

            rows =
              products
              |> Enum.with_index(1)
              |> Enum.map(fn {product, line} ->
                %{
                  line: line,
                  values: export_row(product, lookup),
                  source_version: fingerprint(product, lookup)
                }
              end)

            preview(staff, target_id, rows, source_id)
          end
        end
      end
    end
  end

  def import_preview(staff, target_id, binary) do
    staff = Identity.fresh_staff(staff)

    with :ok <- import_enabled(target_id),
         :ok <- Identity.authorize(staff, "products.create", target_id),
         :ok <- target_menu_guard(target_id),
         {:ok, rows} <- ProductWorkbook.decode(binary) do
      preview(staff, target_id, rows, nil)
    end
  end

  def apply_changes(
        staff,
        %{branch_id: branch_id, rows: rows, source_branch_id: source_id} = preview,
        choices \\ %{}
      ) do
    staff = Identity.fresh_staff(staff)

    with :ok <- operation_enabled(staff, preview),
         :ok <- Identity.authorize(staff, "products.create", branch_id),
         :ok <- target_menu_guard(branch_id),
         :ok <- source_access(staff, source_id),
         {:ok, fresh} <-
           preview(
             staff,
             branch_id,
             Enum.map(rows, &Map.take(&1, [:line, :values, :source_version])),
             source_id
           ),
         :ok <- unchanged?(preview, fresh) do
      Repo.transaction(fn ->
        Catalogs.lock_tag_membership(:assign)

        Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [
          "product-operations:" <> branch_id
        ])

        lock_preview!(fresh)
        staff = Identity.fresh_staff(staff)

        with :ok <- Identity.authorize(staff, "products.create", branch_id),
             :ok <- source_access(staff, source_id),
             :ok <- target_menu_guard(branch_id),
             :ok <- operation_enabled(staff, fresh) do
          :ok
        else
          {:error, reason} -> Repo.rollback(reason)
        end

        case preview(
               staff,
               branch_id,
               Enum.map(rows, &Map.take(&1, [:line, :values, :source_version])),
               source_id
             ) do
          {:ok, locked} ->
            if unchanged?(preview, locked) != :ok, do: Repo.rollback(:stale_preview)

            target_ids = Enum.flat_map(locked.rows, &List.wrap(&1.target_id))
            target_owners = SharedOwnership.branches_by_id("Product", target_ids)
            category_context = category_context(locked.rows, branch_id)

            {summary, _category_context} =
              Enum.reduce(
                locked.rows,
                {%{created: 0, updated: 0, skipped: 0}, category_context},
                fn row, {acc, ctx} ->
                  choice = Map.get(choices, row.values["source_key"], "skip")

                  case apply_row(staff, branch_id, row, choice, target_owners, ctx) do
                    {:ok, status, category_id} ->
                      {Map.update!(acc, status, &(&1 + 1)),
                       remember_category(ctx, row, category_id, branch_id)}

                    {:error, error} ->
                      Repo.rollback({:row, row.line, error})
                  end
                end
              )

            if summary.created + summary.updated > 0 do
              Catalogs.bump_versions([branch_id])
              Catalogs.invalidate_menu_cache(branch_id)

              branch = Repo.get!(Delivest.Identity.Branch, branch_id)

              case Audit.record(staff, "product.bulk_applied", branch,
                     branch_id: branch_id,
                     publish: false,
                     metadata: %{
                       operation_type: if(source_id, do: "copy", else: "import"),
                       source_branch_id: source_id,
                       created: summary.created,
                       updated: summary.updated,
                       skipped: summary.skipped
                     }
                   ) do
                {:ok, event} -> {summary, event}
                {:error, reason} -> Repo.rollback(reason)
              end
            else
              {summary, nil}
            end

          error ->
            Repo.rollback(error)
        end
      end)
      |> case do
        {:ok, {summary, event}} ->
          if event do
            Repo.after_commit(
              {:product_bulk_event, event.id},
              event,
              fn _, latest -> latest end,
              &notify_after_commit(&1, branch_id)
            )
          end

          {:ok, summary}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp lock_preview!(%{rows: rows, branch_id: branch_id, source_branch_id: source_id}) do
    targets = Enum.flat_map(rows, &List.wrap(&1.target_id))
    sources = if source_id, do: Enum.map(rows, & &1.values["source_key"]), else: []
    SharedOwnership.lock!(Product, targets ++ sources)
    group_ids = Enum.flat_map(rows, &Map.get(&1, :group_ids, []))

    case Modifiers.lock_groups(group_ids) do
      {:ok, _} -> :ok
      {:error, _} -> Repo.rollback(:stale_preview)
    end

    categories =
      rows
      |> Enum.flat_map(fn row ->
        [get_in(row, [:attrs, :category_id]), row[:resolved_category]]
      end)
      |> Enum.filter(&is_binary/1)

    SharedOwnership.lock!(Category, categories)
    SharedOwnership.lock_branches!([branch_id | List.wrap(source_id)])
  end

  defp notify_after_commit(event, branch_id) do
    safe_notify(fn -> Audit.publish(event) end)
    safe_notify(fn -> Cachex.del(:stock_cache, branch_id) end)
  end

  defp safe_notify(fun) do
    fun.()
  rescue
    error -> Logger.warning("product operation notification failed: #{Exception.message(error)}")
  catch
    :exit, reason -> Logger.warning("product operation notification exited: #{inspect(reason)}")
  end

  def copy(staff, selection, source_id, target_id) do
    with {:ok, preview} <- copy_preview(staff, selection, source_id, target_id),
         {:ok, summary} <- apply_changes(staff, preview) do
      {:ok, summary.created}
    end
  end

  defp preview(staff, branch_id, rows, source_id) do
    if length(rows) > 1000,
      do: {:error, :too_many_rows},
      else: do_preview(staff, branch_id, rows, source_id)
  end

  defp do_preview(staff, branch_id, rows, source_id) do
    keys = Enum.map(rows, & &1.values["source_key"])

    cond do
      length(keys) != length(Enum.uniq(keys)) ->
        {:error, :duplicate_source_keys}

      true ->
        lookup = preview_lookup(rows, branch_id)
        refs = reference_lookup(staff, rows, source_id)

        evaluated =
          Enum.map(rows, fn row ->
            case validate_row(staff, branch_id, source_id, row, lookup, refs) do
              {:ok, attrs, group_ids, target, resolved_category} ->
                Map.merge(row, %{
                  resolved_category: resolved_category,
                  source_branch_id: source_id,
                  attrs: attrs,
                  group_ids: group_ids,
                  target_id: target && target.id,
                  target_version: target && fingerprint(target, lookup),
                  update_allowed: target && update_allowed?(staff, branch_id, target, lookup),
                  status: if(target, do: :match, else: :new),
                  errors: []
                })

              {:error, reason} ->
                Map.merge(row, %{
                  status: :error,
                  errors: [reason],
                  target_id: nil,
                  target_version: nil
                })
            end
          end)

        {:ok,
         %{
           branch_id: branch_id,
           source_branch_id: source_id,
           rows: evaluated,
           counts: Enum.frequencies_by(evaluated, & &1.status)
         }}
    end
  end

  defp validate_row(staff, branch_id, source_id, %{values: values} = row, lookup, refs) do
    with :ok <-
           validate_source(source_id, values["source_key"], Map.get(row, :source_version), lookup),
         {:ok, attrs} <- parse_values(values),
         {:ok, target} <- target_for(values["source_key"], branch_id, lookup),
         {:ok, category} <-
           category_ref_preview(staff, branch_id, source_id, attrs[:category_id], lookup),
         {:ok, groups} <- group_refs(staff, branch_id, values["modifier_group_ids"], refs),
         :ok <- media_ref(staff, attrs[:media_id], refs) do
      {:ok, attrs, groups, target, category}
    end
  end

  defp parse_values(values) do
    with true <-
           is_binary(values["source_key"]) and values["source_key"] != "" and
             byte_size(values["source_key"]) <= 128,
         {:ok, price} <- Money.parse(values["price_rub"]),
         {:ok, old_price} <- optional_money(values["old_price_rub"]),
         {:ok, parsed} <-
           Enum.reduce_while(@fields, {:ok, %{}}, fn key, {:ok, acc} ->
             case parse_field(key, values[key]) do
               {:ok, value} -> {:cont, {:ok, Map.put(acc, String.to_existing_atom(key), value)}}
               error -> {:halt, error}
             end
           end) do
      attrs = Map.merge(parsed, %{price: price, old_price: old_price})

      case Product.changeset(%Product{}, attrs) do
        %{valid?: true} -> {:ok, attrs}
        _ -> {:error, :invalid_product_fields}
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_product_fields}
    end
  end

  defp parse_field("measure_unit", ""), do: {:error, :missing_measure_unit}

  defp parse_field(key, value) when key in @bool_fields do
    case value do
      "true" -> {:ok, true}
      "false" -> {:ok, false}
      _ -> {:error, :invalid_boolean}
    end
  end

  defp parse_field(key, value) when key in @int_fields do
    if value in [nil, ""] do
      {:ok, nil}
    else
      case Integer.parse(to_string(value)) do
        {int, ""} -> {:ok, int}
        _ -> {:error, :invalid_integer}
      end
    end
  end

  defp parse_field(key, value) when key in @float_fields do
    if value in [nil, ""] do
      {:ok, nil}
    else
      case Float.parse(to_string(value)) do
        {float, ""} -> {:ok, float}
        _ -> {:error, :invalid_number}
      end
    end
  end

  defp parse_field("tags", value) when value in [nil, ""], do: {:ok, []}

  defp parse_field("tags", value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, tags} when is_list(tags) ->
        if Enum.all?(tags, &is_binary/1), do: {:ok, tags}, else: {:error, :invalid_tags}

      _ ->
        {:error, :invalid_tags}
    end
  end

  defp parse_field(_key, ""), do: {:ok, nil}
  defp parse_field(_key, value), do: {:ok, value}
  defp optional_money(value) when value in [nil, ""], do: {:ok, nil}
  defp optional_money(value), do: Money.parse(value)

  defp target_for(key, branch_id, lookup) do
    key_id = uuid(key)

    case Map.get(lookup.product_mappings, key) do
      nil ->
        if not is_nil(key_id) and branch_id in owners(lookup, key) do
          case Map.get(lookup.products, key_id) do
            %Product{deleted_at: nil} = target -> {:ok, target}
            %Product{} -> {:error, :deleted_target}
            nil -> {:error, :stale_mapping}
          end
        else
          {:ok, nil}
        end

      mapping ->
        target = Map.get(lookup.products, mapping.target_entity_id)

        if not is_nil(key_id) and mapping.target_entity_id != key_id and
             branch_id in owners(lookup, key) do
          {:error, :ambiguous_mapping}
        else
          if target && is_nil(target.deleted_at) &&
               branch_id in owners(lookup, target.id),
             do: {:ok, target},
             else: {:error, :stale_mapping}
        end
    end
  end

  defp validate_target(staff, branch_id, target, owners) do
    if Map.fetch!(owners, target.id) == [branch_id] and
         Identity.authorize(staff, "products.update", branch_id) == :ok,
       do: :ok,
       else: {:error, :shared_or_forbidden_target}
  end

  defp category_ref_preview(_staff, _branch_id, _source_id, nil, _lookup), do: {:ok, nil}

  defp category_ref_preview(staff, branch_id, source_id, category_id, lookup) do
    id = uuid(category_id)
    category_owners = Map.get(lookup.category_owners, id, [])

    cond do
      is_nil(id) ->
        {:error, :invalid_category_reference}

      branch_id in category_owners ->
        {:ok, category_id}

      source_id && source_id in category_owners &&
          Identity.authorize(staff, "categories.read", source_id) == :ok ->
        clone_category_preview_lookup(staff, branch_id, category_id, lookup)

      is_nil(source_id) && Map.has_key?(lookup.categories, id) &&
          Enum.any?(category_owners, &(Identity.authorize(staff, "categories.read", &1) == :ok)) ->
        clone_category_preview_lookup(staff, branch_id, category_id, lookup)

      true ->
        {:error, :invalid_category_reference}
    end
  end

  defp clone_category_preview_lookup(staff, branch_id, category_id, lookup) do
    result =
      case Map.get(lookup.category_mappings, category_id) do
        nil ->
          {:ok, :new_category}

        mapping ->
          if branch_id in Map.get(lookup.category_owners, mapping.target_entity_id, []),
            do: {:ok, mapping.target_entity_id},
            else: {:error, :stale_category_mapping}
      end

    case result do
      {:ok, :new_category} ->
        if Identity.authorize(staff, "categories.create", branch_id) == :ok,
          do: result,
          else: {:error, :forbidden_category}

      other ->
        other
    end
  end

  defp category_ref(_staff, _branch_id, _source_id, nil, _create?, _ctx), do: {:ok, nil}

  defp category_ref(staff, branch_id, source_id, category_id, create?, ctx) do
    category_id = uuid(category_id)
    owners = Map.get(ctx.owners, category_id, [])

    cond do
      branch_id in owners ->
        {:ok, category_id}

      source_id && source_id in owners &&
          Identity.authorize(staff, "categories.read", source_id) == :ok ->
        clone_category(staff, branch_id, category_id, create?, ctx)

      is_nil(source_id) && match?({:ok, _}, Ecto.UUID.cast(category_id)) &&
        Map.has_key?(ctx.categories, category_id) &&
          Enum.any?(
            owners,
            &(Identity.authorize(staff, "categories.read", &1) == :ok)
          ) ->
        clone_category(staff, branch_id, category_id, create?, ctx)

      true ->
        {:error, :invalid_category_reference}
    end
  end

  defp clone_category(staff, branch_id, source_id, false, ctx) do
    case clone_category_preview(branch_id, source_id, ctx) do
      {:ok, :new_category} ->
        if Identity.authorize(staff, "categories.create", branch_id) == :ok,
          do: {:ok, :new_category},
          else: {:error, :forbidden_category}

      other ->
        other
    end
  end

  defp clone_category(staff, branch_id, source_id, true, ctx) do
    case clone_category(staff, branch_id, source_id, false, ctx) do
      {:ok, :new_category} ->
        if Identity.authorize(staff, "categories.create", branch_id) == :ok do
          source = Map.fetch!(ctx.categories, source_id)

          with {:ok, copy} <-
                 Category.changeset(%Category{}, Map.take(source, [:name, :order, :is_active]))
                 |> Repo.insert(),
               {:ok, _} <-
                 Relations.command(Relations.Context.creator(Repo, staff, branch_id, copy.id), %{
                   key: :branch_categories,
                   from: branch_id,
                   to: copy.id,
                   action: {:attach, :preserve}
                 }),
               {:ok, _} <- map_source(source_id, branch_id, "category", copy.id) do
            {:ok, copy.id}
          end
        else
          {:error, :forbidden}
        end

      other ->
        other
    end
  end

  defp clone_category_preview(branch_id, source_id, ctx) do
    case Map.get(ctx.mappings, source_id) do
      nil ->
        {:ok, :new_category}

      mapping ->
        if branch_id in Map.get(ctx.owners, mapping.target_entity_id, []),
          do: {:ok, mapping.target_entity_id},
          else: {:error, :stale_category_mapping}
    end
  end

  defp category_context(rows, branch_id) do
    source_ids =
      rows
      |> Enum.map(&(get_in(&1, [:attrs, :category_id]) |> uuid()))
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    mappings =
      Repo.all(
        from m in ProductOperationMapping,
          where:
            m.source_key in ^source_ids and m.target_branch_id == ^branch_id and
              m.entity_type == "category"
      )
      |> Map.new(&{&1.source_key, &1})

    target_ids = Enum.map(mappings, fn {_, mapping} -> mapping.target_entity_id end)
    ids = Enum.uniq(source_ids ++ target_ids)

    %{
      owners: SharedOwnership.branches_by_id("Category", ids),
      categories:
        Repo.all(from c in Category, where: c.id in ^source_ids) |> Map.new(&{&1.id, &1}),
      mappings: mappings
    }
  end

  defp remember_category(ctx, row, target_id, branch_id) do
    source_id = get_in(row, [:attrs, :category_id]) |> uuid()

    if source_id && target_id && source_id != target_id do
      %{
        ctx
        | mappings: Map.put(ctx.mappings, source_id, %{target_entity_id: target_id}),
          owners: Map.put_new(ctx.owners, target_id, [branch_id])
      }
    else
      ctx
    end
  end

  defp reference_lookup(staff, rows, source_id) do
    group_ids =
      rows
      |> Enum.flat_map(fn row ->
        case row.values["modifier_group_ids"] do
          value when is_binary(value) ->
            String.split(value, ",", trim: true) |> Enum.map(&String.trim/1)

          _ ->
            []
        end
      end)
      |> Enum.map(&uuid/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    media_ids =
      rows |> Enum.map(&uuid(&1.values["media_id"])) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    groups =
      if group_ids == [],
        do: MapSet.new(),
        else:
          ModifierGroup
          |> where([g], g.id in ^group_ids)
          |> select([g], g.id)
          |> Repo.all()
          |> MapSet.new()

    files =
      if media_ids == [],
        do: %{},
        else: MediaFile |> where([f], f.id in ^media_ids) |> Repo.all() |> Map.new(&{&1.id, &1})

    branches =
      if media_ids == [] do
        []
      else
        accessible_media_branches(staff, source_id)
      end

    %{groups: groups, files: files, attached: attached_media(media_ids, branches)}
  end

  defp accessible_media_branches(staff, source_id) do
    if source_id do
      [source_id]
    else
      staff
      |> Identity.list_branch_for_staff()
      |> Enum.filter(&(Identity.authorize(staff, "products.read", &1.id) == :ok))
      |> Enum.map(& &1.id)
    end
  end

  defp attached_media([], _branches), do: MapSet.new()
  defp attached_media(_media_ids, []), do: MapSet.new()

  defp attached_media(media_ids, branches) do
    from(p in Product,
      where:
        p.media_id in ^media_ids and
          p.id in subquery(Relations.branch_targets_query("Product", branches)),
      select: p.media_id,
      distinct: true
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp group_refs(_staff, _branch_id, value, _refs) when value in [nil, ""], do: {:ok, []}

  defp group_refs(staff, branch_id, value, refs) when is_binary(value) do
    ids = String.split(value, ",", trim: true) |> Enum.map(&String.trim/1) |> Enum.map(&uuid/1)

    cond do
      Identity.authorize(staff, "products.read", branch_id) != :ok ->
        {:error, :forbidden_modifier_reference}

      not Enum.any?(ids, &is_nil/1) and length(ids) == length(Enum.uniq(ids)) and
          Enum.all?(
            ids,
            &MapSet.member?(refs.groups, &1)
          ) ->
        {:ok, ids}

      true ->
        {:error, :invalid_modifier_reference}
    end
  end

  defp group_refs(_, _, _, _), do: {:error, :invalid_modifier_reference}

  defp media_ref(_staff, nil, _refs), do: :ok

  defp media_ref(staff, media_id, refs) do
    id = uuid(media_id)
    file = Map.get(refs.files, id)

    if id && file && file.context == :product && not file.is_private &&
         (MapSet.member?(refs.attached, id) or file.owner_id == staff.id),
       do: :ok,
       else: {:error, :invalid_media_reference}
  end

  defp apply_row(_staff, _branch_id, %{status: :error, errors: errors}, _choice, _owners, _ctx),
    do: {:error, errors}

  defp apply_row(_staff, _branch_id, %{status: :match}, "skip", _owners, _ctx),
    do: {:ok, :skipped, nil}

  defp apply_row(staff, branch_id, %{status: :match, target_id: id} = row, "update", owners, ctx) do
    product = Repo.get!(Product, id)

    with :ok <- validate_target(staff, branch_id, product, owners),
         {:ok, attrs} <- resolved_attrs(staff, branch_id, row, ctx),
         {:ok, _} <- Product.changeset(product, attrs) |> Repo.update(),
         :ok <- replace_groups(id, row.group_ids) do
      {:ok, :updated, attrs.category_id}
    end
  end

  defp apply_row(_staff, _branch_id, %{status: :match}, _, _owners, _ctx),
    do: {:error, :invalid_choice}

  defp apply_row(staff, branch_id, %{status: :new} = row, _choice, _owners, ctx) do
    with {:ok, attrs} <- resolved_attrs(staff, branch_id, row, ctx),
         attrs = Map.put(attrs, :slug, unique_slug(attrs.name)),
         {:ok, product} <- Product.changeset(%Product{}, attrs) |> Repo.insert(),
         {:ok, _} <-
           Relations.command(Relations.Context.creator(Repo, staff, branch_id, product.id), %{
             key: :branch_products,
             from: branch_id,
             to: product.id,
             action: {:attach, :preserve}
           }),
         {:ok, _} <- map_source(row.values["source_key"], branch_id, "product", product.id),
         :ok <- replace_groups(product.id, row.group_ids) do
      {:ok, :created, attrs.category_id}
    end
  end

  defp resolved_attrs(staff, branch_id, row, ctx) do
    case category_ref(staff, branch_id, row.source_branch_id, row.attrs.category_id, true, ctx) do
      {:ok, id} -> {:ok, Map.put(row.attrs, :category_id, id)}
      error -> error
    end
  end

  defp replace_groups(product_id, ids) do
    Repo.delete_all(from l in ProductModifierGroup, where: l.product_id == ^product_id)

    rows =
      ids
      |> Enum.with_index()
      |> Enum.map(fn {id, index} -> %{product_id: product_id, group_id: id, position: index} end)

    Repo.insert_all(ProductModifierGroup, rows)
    :ok
  end

  defp map_source(source, branch, type, target) do
    %ProductOperationMapping{}
    |> ProductOperationMapping.changeset(%{
      source_key: source,
      target_branch_id: branch,
      entity_type: type,
      target_entity_id: target
    })
    |> Repo.insert()
  end

  defp unique_slug(name) do
    base = Delivest.Slug.slugify(name) || "product"

    Delivest.Slug.unique(base, fn slug ->
      Repo.exists?(from p in Product, where: p.slug == ^slug)
    end)
  end

  defp unchanged?(old, fresh) do
    identity = fn preview ->
      Enum.map(
        preview.rows,
        &{&1.values["source_key"], &1.status, &1.target_id, &1.target_version,
         &1[:resolved_category], &1.errors}
      )
    end

    if identity.(old) == identity.(fresh), do: :ok, else: {:error, :stale_preview}
  end

  defp source_access(_staff, nil), do: :ok
  defp source_access(staff, id), do: Identity.authorize(staff, "products.read", id)

  defp operation_enabled(_staff, %{source_branch_id: nil, branch_id: branch_id}),
    do: import_enabled(branch_id)

  defp operation_enabled(staff, %{source_branch_id: source_id, branch_id: branch_id, rows: rows}) do
    ids = Enum.map(rows, & &1.values["source_key"])

    if match?({:ok, _}, Ecto.UUID.cast(source_id)) and
         Enum.all?(ids, &match?({:ok, _}, Ecto.UUID.cast(&1))) do
      case copy_preview(staff, ids, source_id, branch_id) do
        {:ok, fresh} ->
          identity = &Map.take(&1, [:values, :source_version])

          if Enum.map(rows, identity) == Enum.map(fresh.rows, identity),
            do: :ok,
            else: {:error, :stale_source}

        error ->
          error
      end
    else
      {:error, :stale_source}
    end
  end

  defp import_enabled(branch_id) do
    if Features.enabled?("product_import", {:branch, branch_id}),
      do: :ok,
      else: {:error, :disabled}
  end

  defp update_allowed?(staff, branch_id, target, lookup),
    do:
      owners(lookup, target.id) == [branch_id] and
        Identity.authorize(staff, "products.update", branch_id) == :ok

  defp target_menu_guard(branch_id) do
    branch =
      if match?({:ok, _}, Ecto.UUID.cast(branch_id)) do
        case Repo.get(Delivest.Identity.Branch, branch_id) do
          nil -> nil
          branch -> Repo.preload(branch, :info)
        end
      end

    if branch && Delivest.Gateway.own?(branch, :menu),
      do: :ok,
      else: {:error, :crm_owned_menu}
  end

  defp different(id, id), do: {:error, :same_branch}
  defp different(_, _), do: :ok

  defp validate_source(nil, _key, _version, _lookup), do: :ok

  defp validate_source(source_id, key, version, lookup) do
    product = Map.get(lookup.products, uuid(key))

    if product && is_nil(product.deleted_at) &&
         source_id in owners(lookup, key) &&
         fingerprint(product, lookup) == version, do: :ok, else: {:error, :stale_source}
  end

  defp fingerprint(product, lookup) do
    data =
      {Map.take(product, [
         :name,
         :price,
         :old_price,
         :description,
         :quantity,
         :weight,
         :measure_unit,
         :calories,
         :proteins,
         :fats,
         :carbohydrates,
         :excise,
         :vat,
         :is_active,
         :tags,
         :suggested,
         :stars_price,
         :stars_reward,
         :category_id,
         :media_id
       ]), groups(lookup, product.id), owners(lookup, product.id)}

    :crypto.hash(:sha256, :erlang.term_to_binary(data))
  end

  defp preview_lookup(rows, branch_id) do
    keys = rows |> Enum.map(& &1.values["source_key"]) |> Enum.filter(&is_binary/1)
    category_ids = rows |> Enum.map(& &1.values["category_id"]) |> Enum.filter(&is_binary/1)

    mappings =
      Repo.all(
        from m in ProductOperationMapping,
          where:
            m.source_key in ^(keys ++ category_ids) and m.target_branch_id == ^branch_id and
              m.entity_type in ["product", "category"]
      )

    product_mappings =
      mappings |> Enum.filter(&(&1.entity_type == "product")) |> Map.new(&{&1.source_key, &1})

    category_mappings =
      mappings |> Enum.filter(&(&1.entity_type == "category")) |> Map.new(&{&1.source_key, &1})

    product_ids =
      Enum.reject(Enum.map(keys, &uuid/1), &is_nil/1) ++
        Enum.map(product_mappings, fn {_, m} -> m.target_entity_id end)

    category_ids =
      Enum.reject(Enum.map(category_ids, &uuid/1), &is_nil/1) ++
        Enum.map(category_mappings, fn {_, m} -> m.target_entity_id end)

    product_ids = Enum.uniq(product_ids)
    category_ids = Enum.uniq(category_ids)

    products = Repo.all(from p in Product, where: p.id in ^product_ids) |> Map.new(&{&1.id, &1})

    categories =
      Repo.all(from c in Category, where: c.id in ^category_ids) |> Map.new(&{&1.id, &1})

    product_lookup(product_ids)
    |> Map.merge(%{
      products: products,
      product_mappings: product_mappings,
      categories: categories,
      category_mappings: category_mappings,
      category_owners: SharedOwnership.branches_by_id("Category", category_ids)
    })
  end

  defp uuid(value) when is_binary(value) do
    case Relations.uuid(value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp uuid(_), do: nil

  defp product_lookup(ids) do
    ids = Enum.uniq(ids)

    groups =
      Repo.all(
        from l in ProductModifierGroup,
          where: l.product_id in ^ids,
          order_by: [asc: l.product_id, asc: l.position],
          select: {l.product_id, l.group_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    %{owners: SharedOwnership.branches_by_id("Product", ids), groups: groups}
  end

  defp owners(lookup, id), do: Map.get(lookup.owners, uuid(id), [])
  defp groups(lookup, id), do: Map.get(lookup.groups, id, [])

  defp validate_export_categories(products, branch_id) do
    ids = products |> Enum.map(& &1.category_id) |> Enum.reject(&is_nil/1)
    owners = SharedOwnership.branches_by_id("Category", ids)

    if Enum.all?(ids, &(branch_id in Map.get(owners, &1, []))),
      do: :ok,
      else: {:error, :invalid_category_reference}
  end

  defp export_row(product, lookup) do
    Map.new(ProductWorkbook.headers(), fn key ->
      value =
        case key do
          "schema_version" -> "delivest-products-v1"
          "source_key" -> product.id
          "price_rub" -> Money.input(product.price)
          "old_price_rub" -> Money.input(product.old_price)
          "modifier_group_ids" -> Enum.join(groups(lookup, product.id), ",")
          "tags" -> Jason.encode!(product.tags || [])
          field -> Map.get(product, String.to_existing_atom(field))
        end

      {key,
       if(is_atom(value) and not is_nil(value),
         do: Atom.to_string(value),
         else: to_string(value || "")
       )}
    end)
  end
end
