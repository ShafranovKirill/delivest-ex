defmodule Delivest.SiteSnapshot.ImportPlan do
  @moduledoc """
  Turns validated archive data into one import plan: target branches, entity
  mappings, relations, media references and post-commit actions.

  The plan is built and checked under the global import lock before any S3
  write. `preflight!/1` is run again after the upload, because normal admin
  activity can change ownership while files are being stored.
  """

  import Ecto.Query

  alias Delivest.{Repo, Relations}
  alias Delivest.Delivery.Zone
  alias Delivest.Identity.Branch

  alias Delivest.Net.{
    Modifier,
    Product,
    ProductModifierGroup
  }

  alias Delivest.Relations.EntityRelation
  alias Delivest.SiteSnapshot.{Branches, Fields, Mapping}

  @catalog_order ~w(categories groups media tags products modifiers)

  def build_branch(manifest, branch_id, data) do
    entry = %{
      source_id: data["branch_id"],
      target_id: branch_id,
      data: data,
      membership: membership(data, Fields.sections())
    }

    finish(
      :branch,
      Fields.sections(),
      [entry],
      %{data["branch_id"] => branch_id},
      manifest,
      %{
        branches_created: 0,
        branches_updated: 1
      },
      data["public_bucket"]
    )
    |> Map.put(:franchise, data["franchise"])
  end

  def build_franchise(manifest, data, sections) do
    {branches, counts} = prepare_branches!(manifest, data)

    entries =
      Enum.map(data["branches"], fn entry ->
        %{
          source_id: entry["branch_id"],
          target_id: Map.fetch!(branches, entry["branch_id"]),
          data: entry,
          membership: membership(entry, sections)
        }
      end)

    finish(:franchise, sections, entries, branches, manifest, counts, data["public_bucket"])
    |> Map.merge(%{
      franchise: data["franchise"],
      documents: data["documents"],
      integrations: data["integrations"]
    })
  end

  def preflight!(plan) do
    target_ids = MapSet.new(Map.values(plan.branches))

    Enum.each(plan.catalog, fn {type, entries} ->
      schema = Fields.catalog_schemas()[type]
      owners = branch_owners(type, Map.values(entries))

      Enum.each(entries, fn {_source_id, target_id} ->
        assert_target_ownership!(type, schema, target_id, target_ids, owners)
      end)
    end)

    assert_zones!(plan.entries)
    plan
  end

  defp finish(scope, sections, entries, branches, manifest, counts, public_bucket) do
    target_ids = MapSet.new(Map.values(branches))
    grouped = collect_catalog(entries, sections)
    {catalog, catalog_counts} = resolve_catalog(manifest, grouped, branches, target_ids)
    links = resolve_links(entries, catalog)

    remapped =
      Enum.map(entries, fn entry ->
        data =
          entry.data
          |> then(fn value ->
            if :catalog in sections, do: remap_catalog(value, catalog), else: value
          end)
          |> then(fn value ->
            if :storefront in sections, do: remap_zones(value, catalog), else: value
          end)

        %{entry | data: data}
      end)

    plan = %{
      scope: scope,
      sections: sections,
      public_bucket: public_bucket,
      branches: branches,
      entries: remapped,
      catalog: catalog,
      links: links,
      media_ids:
        catalog
        |> Map.get("media", %{})
        |> Map.values()
        |> Enum.uniq(),
      counts: Map.merge(counts, catalog_counts)
    }

    preflight!(plan)
  end

  defp membership(entry, sections) do
    types =
      if :catalog in sections, do: ~w(categories products), else: []

    Map.new(types, fn type -> {type, MapSet.new(Enum.map(entry[type] || [], & &1["id"]))} end)
  end

  defp prepare_branches!(manifest, data) do
    source = manifest["source_installation"]

    {branches, counts, _used} =
      Enum.reduce(
        data["branches"],
        {%{}, %{branches_created: 0, branches_updated: 0}, MapSet.new()},
        fn entry, {branches, counts, used} ->
          source_id = entry["branch_id"]
          attrs = entry["branch"]

          {branch, created?} =
            case Branches.find_target(source, source_id, attrs["slug"]) do
              nil ->
                {Branches.put!(%Branch{}, attrs), true}

              %Branch{} = branch ->
                # Validate before upload, defer the write until the catalog is locked.
                Branches.changeset!(branch, attrs)
                {branch, false}
            end

          if MapSet.member?(used, branch.id) do
            abort!({:ambiguous_branch, source_id, branch.id})
          end

          Branches.put_mapping!(source, branch.id, source_id)

          state = if created?, do: :branches_created, else: :branches_updated

          {Map.put(branches, source_id, branch.id), Map.update!(counts, state, &(&1 + 1)),
           MapSet.put(used, branch.id)}
        end
      )

    {branches, counts}
  end

  defp collect_catalog(entries, sections) do
    types =
      if :catalog in sections, do: @catalog_order, else: []

    types = if :storefront in sections, do: types ++ ["zones"], else: types
    schemas = Fields.catalog_schemas()

    Enum.reduce(entries, %{}, fn entry, grouped ->
      Enum.reduce(types, grouped, fn type, grouped ->
        Enum.reduce(entry.data[type] || [], grouped, fn item, grouped ->
          add_grouped(grouped, type, schemas[type], item, entry.source_id)
        end)
      end)
    end)
  end

  defp add_grouped(grouped, type, schema, item, branch_id) do
    source_id = item["id"]

    group =
      grouped
      |> Map.get(type, %{})
      |> Map.get(source_id, %{schema: schema, item: item, branches: MapSet.new()})

    cond do
      type == "zones" and MapSet.size(group.branches) > 0 and
          not MapSet.member?(group.branches, branch_id) ->
        abort!({:entity_conflict, type, source_id})

      not same_item?(type, group.item, item) ->
        abort!({:entity_conflict, type, source_id})

      true ->
        group = %{group | branches: MapSet.put(group.branches, branch_id)}
        Map.update(grouped, type, %{source_id => group}, &Map.put(&1, source_id, group))
    end
  end

  defp same_item?("products", left, right) do
    Map.put(left, "tags", Enum.sort(left["tags"] || [])) ==
      Map.put(right, "tags", Enum.sort(right["tags"] || []))
  end

  defp same_item?(_type, left, right), do: left == right

  defp resolve_catalog(manifest, grouped, branches, target_ids) do
    source = manifest["source_installation"]

    Enum.reduce(grouped, {%{}, %{created: 0, updated: 0}}, fn {type, entries},
                                                              {catalog, counts} ->
      resolution = resolution_context(source, type, entries)

      {targets, counts, _resolution} =
        Enum.reduce(entries, {%{}, counts, resolution}, fn {source_id, group},
                                                           {targets, counts, resolution} ->
          target_id = resolve_target(type, group, branches, target_ids, resolution)

          resolution =
            Enum.reduce(group.branches, resolution, fn branch_source, resolution ->
              put_catalog_mapping!(
                resolution,
                source,
                type,
                Map.fetch!(branches, branch_source),
                source_id,
                target_id
              )
            end)

          state =
            if MapSet.member?(resolution.existing, canonical_id(target_id)),
              do: :updated,
              else: :created

          {Map.put(targets, source_id, target_id), Map.update!(counts, state, &(&1 + 1)),
           resolution}
        end)

      {Map.put(catalog, type, targets),
       Map.put(counts, String.to_existing_atom(type), map_size(targets))}
    end)
  end

  defp resolution_context(source, type, entries) do
    source_ids = Map.keys(entries)

    source_mappings =
      Repo.all(
        from m in Mapping,
          where:
            m.source_installation_id == ^source and m.entity_type == ^type and
              m.source_id in ^source_ids
      )

    slugs =
      if type == "products" do
        values =
          entries
          |> Map.values()
          |> Enum.map(& &1.item["slug"])
          |> Enum.reject(&is_nil/1)

        Repo.all(from p in Product, where: p.slug in ^values)
        |> Map.new(&{&1.slug, &1})
      else
        %{}
      end

    candidate_ids =
      (source_ids ++
         Enum.map(source_mappings, & &1.target_id) ++ Enum.map(slugs, fn {_, p} -> p.id end))
      |> Enum.map(&canonical_id/1)
      |> Enum.uniq()

    mappings =
      Repo.all(
        from m in Mapping,
          where:
            m.source_installation_id == ^source and m.entity_type == ^type and
              (m.source_id in ^source_ids or m.target_id in ^candidate_ids)
      )

    schema = Map.fetch!(Fields.catalog_schemas(), type)

    existing =
      Repo.all(from entity in schema, where: entity.id in ^candidate_ids, select: entity.id)
      |> Enum.map(&canonical_id/1)
      |> MapSet.new()

    %{
      mappings: Enum.group_by(mappings, &canonical_id(&1.source_id)),
      by_source:
        Map.new(mappings, &{{&1.target_branch_id, canonical_id(&1.source_id)}, &1.target_id}),
      by_target:
        Map.new(mappings, &{{&1.target_branch_id, canonical_id(&1.target_id)}, &1.source_id}),
      existing: existing,
      slugs: slugs,
      owners: branch_owners(type, candidate_ids)
    }
  end

  defp branch_owners("zones", ids) do
    Repo.all(from z in Zone, where: z.id in ^ids, select: {z.id, z.branch_id})
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp branch_owners(type, ids) when type in ~w(categories products) do
    {:ok, entity_type} = Relations.target_type(type)

    Repo.all(from owner in Relations.owners_query(entity_type), where: owner.to_id in ^ids)
    |> Map.new(&{&1.id, &1.owner_ids})
  end

  defp branch_owners("groups", ids) do
    Repo.all(
      from l in ProductModifierGroup,
        join: r in EntityRelation,
        on:
          r.to_id == l.product_id and r.to_entity_type == "Product" and
            r.from_entity_type == "Branch",
        where: l.group_id in ^ids,
        select: {l.group_id, r.from_id}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp branch_owners("modifiers", ids) do
    Repo.all(
      from m in Modifier,
        join: l in ProductModifierGroup,
        on: l.group_id == m.group_id,
        join: r in EntityRelation,
        on:
          r.to_id == l.product_id and r.to_entity_type == "Product" and
            r.from_entity_type == "Branch",
        where: m.id in ^ids,
        select: {m.id, r.from_id}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp branch_owners("tags", ids) do
    selected_ids = MapSet.new(ids)

    Repo.all(
      from p in Product,
        join: r in EntityRelation,
        on: r.to_id == p.id and r.to_entity_type == "Product" and r.from_entity_type == "Branch",
        where: fragment("? && ?::varchar[]", p.tags, ^ids),
        select: {p.tags, r.from_id}
    )
    |> Enum.flat_map(fn {tags, branch_id} ->
      for id <- tags,
          MapSet.member?(selected_ids, canonical_id(id)),
          do: {canonical_id(id), branch_id}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp branch_owners("media", ids) do
    Repo.all(
      from p in Product,
        join: r in EntityRelation,
        on: r.to_id == p.id and r.to_entity_type == "Product" and r.from_entity_type == "Branch",
        where: p.media_id in ^ids,
        select: {p.media_id, r.from_id}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp resolve_target(type, group, branches, target_ids, resolution) do
    rows = Map.get(resolution.mappings, canonical_id(group.item["id"]), [])

    targets = rows |> Enum.map(& &1.target_id) |> Enum.uniq()

    case targets do
      [target_id] ->
        assert_target_ownership!(type, group.schema, target_id, target_ids, resolution.owners)
        target_id

      [_ | _] ->
        abort!(
          {:conflicting_mapping, type, group.item["id"], Enum.map(rows, & &1.target_branch_id)}
        )

      [] ->
        target_id = candidate_id(type, group, branches, target_ids, resolution)
        assert_target_ownership!(type, group.schema, target_id, target_ids, resolution.owners)
        target_id
    end
  end

  defp candidate_id("zones", group, branches, _target_ids, resolution) do
    target_branch = branches |> Map.fetch!(Enum.at(group.branches, 0))

    case Map.get(resolution.owners, canonical_id(group.item["id"])) do
      [^target_branch] -> group.item["id"]
      _ -> Ecto.UUID.generate()
    end
  end

  defp candidate_id("products", group, _branches, target_ids, resolution) do
    item = group.item

    case Map.get(resolution.slugs, item["slug"]) do
      nil ->
        candidate_by_source_id("products", item["id"], target_ids, resolution)

      %Product{id: id} ->
        if any_plan_branch?("Product", id, target_ids, resolution.owners) do
          id
        else
          abort!({:shared_catalog_conflict, "Product", id})
        end
    end
  end

  defp candidate_id("categories", group, _branches, target_ids, resolution),
    do: candidate_by_source_id("categories", group.item["id"], target_ids, resolution)

  defp candidate_id(type, group, _branches, target_ids, resolution)
       when type in ~w(groups modifiers tags media) do
    candidate_by_source_id(type, group.item["id"], target_ids, resolution)
  end

  defp candidate_by_source_id(type, source_id, target_ids, resolution) do
    case MapSet.member?(resolution.existing, canonical_id(source_id)) do
      false ->
        source_id

      true ->
        if any_plan_branch?(type, source_id, target_ids, resolution.owners),
          do: source_id,
          else: Ecto.UUID.generate()
    end
  end

  defp any_plan_branch?(_type, id, target_ids, owners),
    do: owners |> Map.get(canonical_id(id), []) |> any_in?(target_ids)

  defp any_in?(ids, target_ids), do: Enum.any?(ids, &MapSet.member?(target_ids, &1))

  defp canonical_id(id), do: String.downcase(id)

  defp assert_target_ownership!(type, _schema, target_id, target_ids, owners) do
    owners = owners |> Map.get(canonical_id(target_id), []) |> MapSet.new()

    if MapSet.subset?(owners, target_ids) do
      :ok
    else
      outside = MapSet.difference(owners, target_ids) |> MapSet.to_list()
      abort!({:shared_catalog_conflict, type, target_id, outside})
    end
  end

  defp put_catalog_mapping!(resolution, source, type, target_branch_id, source_id, target_id) do
    source_key = canonical_id(source_id)
    target_key = canonical_id(target_id)
    existing = Map.get(resolution.by_source, {target_branch_id, source_key})

    cond do
      existing && canonical_id(existing) == target_key ->
        resolution

      existing ->
        abort!({:conflicting_mapping, type, source_id, [existing, target_id]})

      Map.has_key?(resolution.by_target, {target_branch_id, target_key}) ->
        abort!({:conflicting_mapping, type, source_id, [target_branch_id]})

      true ->
        Repo.insert!(%Mapping{
          source_installation_id: source,
          target_branch_id: target_branch_id,
          entity_type: type,
          source_id: source_id,
          target_id: target_id
        })

        resolution
        |> Map.update!(:by_source, &Map.put(&1, {target_branch_id, source_key}, target_id))
        |> Map.update!(:by_target, &Map.put(&1, {target_branch_id, target_key}, source_id))
    end
  end

  defp resolve_links(entries, catalog) do
    entries
    |> Enum.flat_map(fn entry -> entry.data["links"] || [] end)
    |> Enum.reduce(%{}, fn link, links ->
      key = {link["product_id"], link["group_id"]}

      case Map.fetch(links, key) do
        :error ->
          Map.put(links, key, link)

        {:ok, existing} ->
          if existing["position"] == link["position"] do
            links
          else
            abort!({:entity_conflict, "links", "#{elem(key, 0)}/#{elem(key, 1)}"})
          end
      end
    end)
    |> Enum.map(fn {_key, link} ->
      %{
        "product_id" => Map.fetch!(catalog["products"], link["product_id"]),
        "group_id" => Map.fetch!(catalog["groups"], link["group_id"]),
        "position" => link["position"]
      }
    end)
  end

  defp remap_catalog(data, catalog) do
    update = fn type, fun ->
      Enum.map(data[type] || [], fn item ->
        item
        |> Map.put("id", Map.fetch!(catalog, type) |> Map.fetch!(item["id"]))
        |> fun.()
      end)
    end

    data
    |> Map.put("categories", update.("categories", & &1))
    |> Map.put("groups", update.("groups", & &1))
    |> Map.put(
      "media",
      update.("media", fn item ->
        Map.update!(item, "owner_id", fn owner ->
          Map.get(catalog["products"] || %{}, owner, owner)
        end)
      end)
    )
    |> Map.put("tags", update.("tags", & &1))
    |> Map.put(
      "products",
      update.("products", fn item ->
        item
        |> Map.update!("category_id", &mapped_id(catalog, "categories", &1))
        |> Map.update!("media_id", &mapped_id(catalog, "media", &1))
        |> Map.update!("tags", fn tags ->
          Enum.map(tags || [], &mapped_id(catalog, "tags", &1))
        end)
      end)
    )
    |> Map.put(
      "modifiers",
      update.("modifiers", fn item ->
        Map.update!(item, "group_id", &mapped_id(catalog, "groups", &1))
      end)
    )
    |> Map.update!("frontpad_ids", fn bindings ->
      Enum.map(bindings, fn binding ->
        collection = Map.fetch!(Fields.frontpad_catalog_types(), binding["entity_type"])
        Map.update!(binding, "entity_id", &mapped_id(catalog, collection, &1))
      end)
    end)
    |> Map.put("links", [])
  end

  defp remap_zones(data, catalog) do
    Map.update(data, "zones", [], fn zones ->
      Enum.map(zones, fn item ->
        Map.update!(item, "id", &Map.fetch!(catalog["zones"], &1))
      end)
    end)
  end

  defp mapped_id(_catalog, _type, nil), do: nil

  defp mapped_id(catalog, type, source_id),
    do: Map.fetch!(catalog, type) |> Map.fetch!(source_id)

  defp assert_zones!(entries) do
    ids = for entry <- entries, zone <- entry.data["zones"] || [], do: zone["id"]

    owners =
      Repo.all(from zone in Zone, where: zone.id in ^ids, select: {zone.id, zone.branch_id})
      |> Map.new(fn {id, branch_id} -> {canonical_id(id), branch_id} end)

    Enum.each(entries, fn entry ->
      Enum.each(entry.data["zones"] || [], fn zone ->
        case Map.get(owners, canonical_id(zone["id"])) do
          nil -> :ok
          owner when owner == entry.target_id -> :ok
          _ -> abort!(:zone_conflict)
        end
      end)
    end)
  end

  defp abort!(reason), do: throw({:snapshot_abort, reason})
end
