defmodule Delivest.Relations.Links do
  @moduledoc "Typed cross-module memberships in entity_relations."
  @behaviour Relix.Relations.Provider
  import Ecto.Query
  alias Delivest.Relations.{Directory, EntityRelation}

  @pairs %{
    segment_branches: {:segment, :branch, :segment_id, :branch_id},
    segment_manual_members: {:segment, :client, :segment_id, :client_id},
    marketing_policy_branches: {:marketing_policy, :branch, :policy_id, :branch_id},
    marketing_policy_excluded_clients: {:marketing_policy, :client, :policy_id, :client_id},
    marketing_policy_excluded_segments: {:marketing_policy, :segment, :policy_id, :segment_id},
    popular_products: {:product, :branch, :product_id, :branch_id}
  }
  def pairs, do: @pairs

  def allowed_pair?(from, to),
    do:
      Enum.any?(@pairs, fn {_, {source, target, _, _}} ->
        from == type_name(source) and to == type_name(target)
      end)

  @impl true
  def definitions do
    read = %{
      consumer: :service,
      limits: :internal,
      archive: :retained,
      denial_test: "test/delivest/relations_links_test.exs",
      budget: 1
    }

    write = %{
      consumer: :service,
      limits: :internal,
      archive: :active,
      denial_test: "test/delivest/relations_links_test.exs",
      authority: :edit_all,
      effects: [:menu]
    }

    questions =
      Enum.map(@pairs, fn {key, {source, target, _, _}} ->
        effects =
          case key do
            :popular_products -> [:menu]
            key when key in [:segment_branches, :segment_manual_members] -> [:segments]
            _ -> [:marketing]
          end

        write = %{write | effects: effects}

        %{
          key: key,
          version: 1,
          scope: :installation,
          policy: :service,
          cardinality: :many_to_many,
          identity: :target,
          sources: [:direct],
          lifecycle: :retained,
          ordering: [{:target_id, :asc, :last}],
          definition: "lib/delivest/relations/links.ex",
          from: source,
          to: target,
          fact: %{
            identity: :typed_pair,
            metadata: :json_object,
            from_policy: :edit_all,
            to_policy: :edit_all
          },
          operations: %{
            grouped: read,
            exists: read,
            attach: write,
            detach: %{write | archive: :maintenance}
          }
        }
      end)

    %{
      types: %{
        segment: :uuid,
        branch: :uuid,
        client: :uuid,
        marketing_policy: :uuid,
        product: :uuid
      },
      scopes: [:installation],
      policies: [:service, :edit_all],
      lifecycles: [:retained, :active, :maintenance],
      projections: %{},
      filters: %{},
      questions: questions,
      limits: %{
        internal: %{
          string_bytes: 4096,
          token_bytes: 64,
          page_default: 20,
          page_max: 100,
          sources_max: 256,
          group_default: 20,
          group_max: 20,
          items_max: 4096
        }
      }
    }
  end

  @impl true
  def read(
        %Delivest.Relations.Context{} = context,
        %{
          key: {:links, key},
          version: 1,
          scope: :installation,
          filters: %{},
          order: order,
          operation: {:exists, source, target}
        } = input
      ) do
    with :ok <- Delivest.Relations.Context.authorize(context, :service),
         {:ok, definition} <- Relix.Relations.lookup(Directory, {:links, key}),
         {:ok, _} <- Relix.Relations.operation(definition, :exists),
         true <- order == definition.ordering and input.filters == %{} and map_size(input) == 6,
         {:ok, {_, source_id}} <- Relix.Relations.reference(Directory, definition.from, source),
         {:ok, {_, target_id}} <- Relix.Relations.reference(Directory, definition.to, target) do
      value =
        context.repo.exists?(
          from r in EntityRelation,
            where: r.from_entity_type == ^type_name(definition.from) and r.from_id == ^source_id,
            where: r.to_entity_type == ^type_name(definition.to) and r.to_id == ^target_id
        )

      {:ok, %{value: value, origin: %{kind: :direct}}}
    else
      _ -> {:error, :forbidden}
    end
  end

  def read(_, _), do: {:error, :forbidden}

  @impl true
  def load_set(
        %Delivest.Relations.Context{} = context,
        %{
          key: {:links, key},
          version: 1,
          scope: :installation,
          order: order,
          items_max: items_max,
          operation: {action, sources}
        } =
          input
      )
      when action == :grouped and is_list(sources) do
    with :ok <- Delivest.Relations.Context.authorize(context, :service),
         {:ok, definition} <- Relix.Relations.lookup(Directory, {:links, key}),
         {:ok, profile} <- Relix.Relations.operation(definition, action),
         true <-
           map_size(input) == 6 and order == definition.ordering and
             items_max == profile.limits.items_max,
         true <- length(sources) <= profile.limits.sources_max,
         true <- length(sources) == length(Enum.uniq(sources)),
         true <-
           Enum.all?(
             sources,
             &(Relix.Relations.reference(Directory, definition.from, &1) == {:ok, &1})
           ) do
      ids = Enum.map(sources, &elem(&1, 1))

      rows =
        context.repo.all(
          from r in EntityRelation,
            where:
              r.from_entity_type == ^type_name(definition.from) and
                r.to_entity_type == ^type_name(definition.to),
            where: r.from_id in ^ids,
            order_by: [r.from_id, r.to_id],
            limit: ^(input.items_max + 1),
            select: {r.from_id, r.to_id}
        )

      if length(rows) > input.items_max do
        {:error, :unavailable}
      else
        groups = Enum.group_by(rows, &elem(&1, 0), fn {_, id} -> {definition.to, id} end)
        {:ok, Map.new(sources, fn ref -> {ref, Map.get(groups, elem(ref, 1), [])} end)}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  def load_set(_, _), do: {:error, :forbidden}

  @impl true
  def command(
        %Delivest.Relations.Context{purpose: :maintenance, actor: :service, scope: :installation} =
          context,
        %{
          key: {:links, key},
          from: {source_type, source_id},
          to: {target_type, target_id},
          action: action
        } = input
      )
      when map_size(input) == 4 do
    with true <- context.repo.in_transaction?(),
         {:ok, definition} <- Relix.Relations.lookup(Directory, {:links, key}),
         true <- definition.from == source_type and definition.to == target_type,
         {:ok, _intent} <- Relix.Relations.Direct.prepare(definition, input) do
      case action do
        {:attach, {:replace, %{"position" => position} = payload}}
        when key == :popular_products and map_size(payload) == 1 and
               is_integer(position) and position >= 0 and position <= 2_147_483_647 ->
          popular_add!(context.repo, source_id, target_id, position)
          popular_reorder!(context.repo, source_id, target_id, position)
          {:ok, %{status: :attached}}

        :detach when key == :popular_products ->
          popular_remove!(context.repo, source_id, target_id)
          {:ok, %{status: :detached}}

        {:attach, :preserve} when key != :popular_products ->
          attach!(context.repo, key, source_id, [target_id])
          {:ok, %{status: :attached}}

        :detach ->
          detach!(context.repo, key, source_id, [target_id])
          {:ok, %{status: :detached}}

        _ ->
          {:error, :forbidden}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  def command(_, _), do: {:error, :forbidden}

  def query(:segment_branches) do
    check!(:segment_branches, :grouped)

    from r in EntityRelation,
      where: r.from_entity_type == "Segment" and r.to_entity_type == "Branch",
      select: %{
        id: r.id,
        segment_id: type(r.from_id, :binary_id),
        branch_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def query(:segment_manual_members) do
    check!(:segment_manual_members, :grouped)

    from r in EntityRelation,
      where: r.from_entity_type == "Segment" and r.to_entity_type == "Client",
      select: %{
        id: r.id,
        segment_id: type(r.from_id, :binary_id),
        client_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def query(:marketing_policy_branches) do
    check!(:marketing_policy_branches, :grouped)

    from r in EntityRelation,
      where: r.from_entity_type == "MarketingPolicy" and r.to_entity_type == "Branch",
      select: %{
        id: r.id,
        policy_id: type(r.from_id, :binary_id),
        branch_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def query(:marketing_policy_excluded_clients) do
    check!(:marketing_policy_excluded_clients, :grouped)

    from r in EntityRelation,
      where: r.from_entity_type == "MarketingPolicy" and r.to_entity_type == "Client",
      select: %{
        id: r.id,
        policy_id: type(r.from_id, :binary_id),
        client_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def query(:marketing_policy_excluded_segments) do
    check!(:marketing_policy_excluded_segments, :grouped)

    from r in EntityRelation,
      where: r.from_entity_type == "MarketingPolicy" and r.to_entity_type == "Segment",
      select: %{
        id: r.id,
        policy_id: type(r.from_id, :binary_id),
        segment_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def query(:popular_products) do
    check!(:popular_products, :grouped)

    from r in EntityRelation,
      where: r.from_entity_type == "Product" and r.to_entity_type == "Branch",
      select: %{
        id: r.id,
        product_id: type(r.from_id, :binary_id),
        branch_id: type(r.to_id, :binary_id),
        inserted_at: r.inserted_at,
        updated_at: r.updated_at,
        position: type(fragment("(?->>'position')::integer", r.payload), :integer)
      }
  end

  def sql(key) do
    check!(key, :grouped)
    {source, target, source_column, target_column} = pair!(key)

    "(SELECT id, from_id AS #{source_column}, to_id AS #{target_column}, " <>
      "(payload->>'position')::integer AS position, inserted_at, updated_at " <>
      "FROM entity_relations WHERE from_entity_type = '#{type_name(source)}' " <>
      "AND to_entity_type = '#{type_name(target)}')"
  end

  def attach!(repo, key, source_id, target_ids),
    do: write!(repo, key, source_id, target_ids, :attach)

  def detach!(repo, key, source_id, target_ids),
    do: write!(repo, key, source_id, target_ids, :detach)

  def replace!(repo, key, source_id, target_ids),
    do: write!(repo, key, source_id, target_ids, :replace)

  def popular_add!(repo, product_id, branch_id, position)
      when is_integer(position) and position >= 0 and position <= 2_147_483_647 do
    true = repo.in_transaction?()
    definition = check!(:popular_products, :attach)
    product_id = uuid!(:product, product_id)
    branch_id = uuid!(:branch, branch_id)

    {:ok, _} =
      Relix.Relations.Direct.prepare(definition, %{
        key: {:links, :popular_products},
        from: {:product, product_id},
        to: {:branch, branch_id},
        action: {:attach, {:replace, %{"position" => position}}}
      })

    now = NaiveDateTime.utc_now(:second)

    repo.insert_all(
      EntityRelation,
      [
        %{
          id: Ecto.UUID.generate(),
          from_entity_type: "Product",
          from_id: product_id,
          to_entity_type: "Branch",
          to_id: branch_id,
          payload: %{"position" => position},
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: [:from_entity_type, :from_id, :to_entity_type, :to_id]
    )
  end

  def popular_remove!(repo, product_id, branch_id) do
    true = repo.in_transaction?()
    definition = check!(:popular_products, :detach)
    product_id = uuid!(:product, product_id)
    branch_id = uuid!(:branch, branch_id)

    {:ok, _} =
      Relix.Relations.Direct.prepare(definition, %{
        key: {:links, :popular_products},
        from: {:product, product_id},
        to: {:branch, branch_id},
        action: :detach
      })

    repo.delete_all(
      from r in EntityRelation,
        where: r.from_entity_type == "Product" and r.from_id == ^product_id,
        where: r.to_entity_type == "Branch" and r.to_id == ^branch_id
    )
  end

  def popular_clear!(repo, branch_id) do
    true = repo.in_transaction?()
    check!(:popular_products, :detach)
    branch_id = uuid!(:branch, branch_id)

    repo.delete_all(
      from r in EntityRelation,
        where:
          r.from_entity_type == "Product" and r.to_entity_type == "Branch" and
            r.to_id == ^branch_id
    )
  end

  def popular_replace!(repo, branch_id, product_ids) when is_list(product_ids) do
    true = repo.in_transaction?()
    true = length(product_ids) <= 2_147_483_647
    definition = check!(:popular_products, :attach)
    branch_id = uuid!(:branch, branch_id)
    products = Enum.map(product_ids, &uuid!(:product, &1))
    true = length(products) == length(Enum.uniq(products))

    if products != [] do
      rows =
        repo.query!(
          "SELECT id FROM products WHERE id = ANY($1::uuid[]) AND deleted_at IS NULL FOR SHARE",
          [Enum.map(products, &Ecto.UUID.dump!/1)]
        )

      if rows.num_rows != length(products), do: raise(ArgumentError, "missing popular product")
    end

    Enum.each(Enum.with_index(products), fn {product_id, position} ->
      {:ok, _} =
        Relix.Relations.Direct.prepare(definition, %{
          key: {:links, :popular_products},
          from: {:product, product_id},
          to: {:branch, branch_id},
          action: {:attach, {:replace, %{"position" => position}}}
        })
    end)

    popular_clear!(repo, branch_id)
    now = NaiveDateTime.utc_now(:second)

    products
    |> Enum.with_index()
    |> Enum.chunk_every(1000)
    |> Enum.each(fn batch ->
      rows =
        Enum.map(batch, fn {product_id, position} ->
          %{
            id: Ecto.UUID.generate(),
            from_entity_type: "Product",
            from_id: product_id,
            to_entity_type: "Branch",
            to_id: branch_id,
            payload: %{"position" => position},
            inserted_at: now,
            updated_at: now
          }
        end)

      repo.insert_all(EntityRelation, rows)
    end)

    {length(products), nil}
  end

  def popular_reorder!(repo, product_id, branch_id, position)
      when is_integer(position) and position >= 0 and position <= 2_147_483_647 do
    true = repo.in_transaction?()
    definition = check!(:popular_products, :attach)
    product_id = uuid!(:product, product_id)
    branch_id = uuid!(:branch, branch_id)

    {:ok, _} =
      Relix.Relations.Direct.prepare(definition, %{
        key: {:links, :popular_products},
        from: {:product, product_id},
        to: {:branch, branch_id},
        action: {:attach, {:replace, %{"position" => position}}}
      })

    repo.update_all(
      from(r in EntityRelation,
        where: r.from_entity_type == "Product" and r.from_id == ^product_id,
        where: r.to_entity_type == "Branch" and r.to_id == ^branch_id
      ),
      set: [payload: %{"position" => position}, updated_at: NaiveDateTime.utc_now(:second)]
    )
  end

  defp write!(repo, key, source_id, target_ids, action) when is_list(target_ids) do
    if key == :popular_products, do: raise(ArgumentError, "popular requires position metadata")
    {source, target, _, _} = pair!(key)
    {:ok, definition} = Relix.Relations.lookup(Directory, {:links, key})
    true = definition.from == source and definition.to == target
    true = repo.in_transaction?()
    source_id = uuid!(source, source_id)
    target_ids = Enum.map(target_ids, &uuid!(target, &1)) |> Enum.uniq()
    definition = check!(key, if(action == :detach, do: :detach, else: :attach))
    if action == :replace, do: check!(key, :detach)

    Enum.each(target_ids, fn target_id ->
      command = %{
        key: {:links, key},
        from: {source, source_id},
        to: {target, target_id},
        action: if(action == :detach, do: :detach, else: {:attach, :preserve})
      }

      {:ok, _} = Relix.Relations.Direct.prepare(definition, command)
    end)

    from_type = type_name(source)
    to_type = type_name(target)

    source_rows =
      repo.query!("SELECT id FROM #{table(source)} WHERE id = $1 FOR UPDATE", [
        Ecto.UUID.dump!(source_id)
      ])

    if source_rows.num_rows != 1, do: raise(ArgumentError, "missing relation source")

    if target_ids != [] do
      target_rows =
        repo.query!("SELECT id FROM #{table(target)} WHERE id = ANY($1::uuid[])", [
          Enum.map(target_ids, &Ecto.UUID.dump!/1)
        ])

      if target_rows.num_rows != length(target_ids),
        do: raise(ArgumentError, "missing relation target")
    end

    base =
      from r in EntityRelation,
        where:
          r.from_entity_type == ^from_type and r.to_entity_type == ^to_type and
            r.from_id == ^source_id

    deleted =
      case action do
        :replace ->
          repo.delete_all(from r in base, where: r.to_id not in ^target_ids) |> elem(0)

        :detach ->
          repo.delete_all(from r in base, where: r.to_id in ^target_ids) |> elem(0)

        :attach ->
          0
      end

    inserted =
      if action == :detach or target_ids == [] do
        0
      else
        now = NaiveDateTime.utc_now(:second)

        rows =
          Enum.map(target_ids, fn id ->
            %{
              id: Ecto.UUID.generate(),
              from_entity_type: from_type,
              from_id: source_id,
              to_entity_type: to_type,
              to_id: id,
              payload: %{},
              inserted_at: now,
              updated_at: now
            }
          end)

        rows
        |> Enum.chunk_every(1000)
        |> Enum.reduce(0, fn batch, count ->
          count +
            (repo.insert_all(EntityRelation, batch,
               on_conflict: :nothing,
               conflict_target: [:from_entity_type, :from_id, :to_entity_type, :to_id]
             )
             |> elem(0))
        end)
      end

    {deleted + inserted, nil}
  end

  defp pair!(key), do: Map.fetch!(@pairs, key)

  defp check!(key, operation) do
    {:ok, definition} = Relix.Relations.lookup(Directory, {:links, key})
    {:ok, _} = Relix.Relations.operation(definition, operation)
    definition
  end

  defp uuid!(type, id) do
    case Relix.Relations.reference(Directory, type, {type, id}) do
      {:ok, {^type, uuid}} -> uuid
      _ -> raise ArgumentError, "invalid relation UUID"
    end
  end

  defp type_name(:marketing_policy), do: "MarketingPolicy"
  defp type_name(type), do: type |> Atom.to_string() |> Macro.camelize()
  defp table(:segment), do: "segments"
  defp table(:branch), do: "branches"
  defp table(:client), do: "clients"
  defp table(:marketing_policy), do: "marketing_policies"
  defp table(:product), do: "products"
end
