defmodule Delivest.Relations.Command do
  @moduledoc "Protected Relix Direct adapter."
  import Ecto.Query
  alias Delivest.Identity
  alias Delivest.Identity.Staff
  alias Delivest.Net.StockProducts
  alias Delivest.Net.{Product, Stock}
  alias Delivest.Identity.Branch
  alias Delivest.Relations.{Context, Directory, EntityRelation, Ownership}
  alias Ecto.Changeset
  alias Relix.Relations.Direct

  @row_fields EntityRelation.__schema__(:fields) -- [:payload]

  def command(%Context{repo: repo, purpose: :editor, actor: staff, scope: scope}, input)
      when is_atom(repo) and is_map(input) and (is_binary(staff) or is_struct(staff, Staff)) do
    command(%Context{repo: repo, purpose: :editor, actor: staff, scope: scope}, input, false)
  end

  def command(
        %Context{repo: repo, purpose: :creator, actor: staff, scope: {branch, target}},
        input
      )
      when is_atom(repo) and is_map(input) and (is_binary(staff) or is_struct(staff, Staff)) do
    case input do
      %{from: ^branch, to: ^target, action: {:attach, _}} ->
        command(%Context{repo: repo, purpose: :editor, actor: staff, scope: branch}, input, true)

      _ ->
        {:error, :forbidden}
    end
  end

  def command(
        %Context{repo: repo, purpose: :maintenance, actor: :service, scope: :installation},
        input
      )
      when is_atom(repo) and is_map(input) do
    transact(repo, fn ->
      with {:ok, pair, intent} <- prepare(input, :installation) do
        execute(repo, :service, pair, intent, false)
      end
    end)
  end

  def command(
        %Context{repo: repo, purpose: :catalog, actor: :catalog, scope: :installation},
        input
      )
      when is_atom(repo) and is_map(input) do
    case input do
      %{action: {:attach, :preserve}} ->
        transact(repo, fn ->
          with {:ok, pair, intent} <- prepare(input, :installation) do
            execute(repo, :catalog, pair, intent, false)
          end
        end)

      _ ->
        {:error, :forbidden}
    end
  end

  def command(_, _), do: {:error, :forbidden}

  defp command(%Context{repo: repo, actor: staff, scope: scope}, input, creator) do
    if is_binary(scope) and Code.ensure_loaded?(repo) and function_exported?(repo, :preload, 2) do
      transact(repo, fn ->
        with {:ok, pair, intent} <- prepare(input, scope) do
          execute(repo, staff, pair, intent, creator)
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  defp prepare(input, scope) do
    with %{key: key, from: from, to: to, action: action} <- input,
         true <- map_size(input) == 4,
         pair when not is_nil(pair) <- Enum.find(Ownership.pairs(), &(&1.forward == key)),
         :ok <- check_scope(scope, from),
         {:ok, definition} <- Relix.Relations.lookup(Directory, {:ownership, key}),
         {:ok, intent} <-
           Direct.prepare(definition, %{
             key: {:ownership, key},
             from: {:branch, from},
             to: {pair.type, to},
             action: action
           }) do
      {:ok, pair, intent}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp check_scope(:installation, _), do: :ok

  defp check_scope(scope, from) do
    with {:ok, branch_id} <- EntityRelation.uuid(from),
         {:ok, ^branch_id} <- EntityRelation.uuid(scope) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp transact(repo, fun) do
    capable? =
      Code.ensure_loaded?(repo) and
        Enum.all?(
          [{:in_transaction?, 0}, {:transact, 1}, {:one, 1}, {:all, 1}, {:exists?, 1}],
          fn {name, arity} -> function_exported?(repo, name, arity) end
        )

    cond do
      not capable? ->
        {:error, :forbidden}

      repo.in_transaction?() ->
        case fun.() do
          {:ok, _} = success ->
            success

          {:error, reason} = error ->
            if function_exported?(repo, :in_multi?, 0) and repo.in_multi?(),
              do: error,
              else: repo.rollback(reason)
        end

      true ->
        repo.transact(fun)
    end
  end

  defp execute(repo, staff, pair, intent, creator) do
    {:branch, branch_id} = intent.from
    {_, target_id} = intent.to
    type = Macro.camelize(to_string(pair.type))

    before_lock = owners(repo, type, target_id)
    product_id = stock_product(repo, pair, target_id)

    target_query =
      from e in pair.table,
        where: e.id == type(^target_id, :binary_id),
        select: e.id,
        lock: "FOR UPDATE"

    target = repo.one(target_query)
    product_lock = lock_stock_product(repo, product_id)

    with :ok <- product_lock,
         :ok <- target_state(repo, pair, target, target_id, intent.action, creator, staff),
         owners <- owners(repo, type, target_id),
         true <- staff in [:service, :catalog] or owners == before_lock,
         true <- pair.type != :stock or product_id == stock_product(repo, pair, target_id),
         true <- not creator or owners == [],
         :ok <-
           lock_branches(
             repo,
             Enum.uniq([branch_id | owners]),
             staff == :service and intent.action == :detach
           ),
         true <-
           staff == :service or pair.type != :stock or intent.action == :detach or
             StockProducts.available?(repo, product_id, Enum.uniq([branch_id | owners])),
         :ok <- authorize(repo, staff, pair, owners, branch_id, creator),
         {:ok, current} <- current(repo, type, branch_id, target_id),
         {:ok, plan} <- Direct.plan(intent, current),
         {:ok, evidence, result, verified_plan} <- perform(repo, pair, intent, plan),
         {:ok, _} <- Direct.verify(intent, verified_plan, evidence) do
      {:ok, result}
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  defp owners(repo, type, target_id) do
    repo.all(
      from er in EntityRelation,
        where:
          er.from_entity_type == "Branch" and er.to_entity_type == ^type and
            er.to_id == ^target_id,
        order_by: er.from_id,
        select: er.from_id
    )
  end

  defp stock_product(_repo, %{type: type}, _id) when type != :stock, do: nil

  defp stock_product(repo, _pair, id),
    do: repo.one(from s in Stock, where: s.id == ^id, select: s.product_id)

  defp lock_stock_product(_repo, nil), do: :ok

  defp lock_stock_product(repo, id) do
    case repo.one(from p in Product, where: p.id == ^id, select: p.id, lock: "FOR UPDATE") do
      nil -> {:error, :forbidden}
      _ -> :ok
    end
  end

  defp target_state(_repo, _pair, nil, _id, _action, _creator, _staff), do: {:error, :forbidden}

  defp target_state(repo, pair, _target, id, action, creator, staff) do
    archived =
      if pair.target_delete == :keep_on_soft_delete do
        repo.exists?(
          from e in pair.table,
            where: e.id == type(^id, :binary_id),
            where: not is_nil(e.deleted_at)
        )
      else
        false
      end

    cond do
      archived and not (action == :detach and staff == :service) -> {:error, :forbidden}
      creator and not created_here?(repo, pair.table, id) -> {:error, :forbidden}
      true -> :ok
    end
  end

  defp created_here?(repo, table, id) do
    # Tables come only from the closed Ownership registry. This excludes an
    # existing orphan from the special new-entity permission path.
    repo.exists?(
      from e in table,
        where: e.id == type(^id, :binary_id),
        where: fragment("xmin::text = (txid_current() % 4294967296)::text")
    )
  end

  defp lock_branches(repo, ids, allow_archived) do
    rows =
      repo.all(
        from b in Branch,
          where: b.id in ^ids,
          order_by: b.id,
          select: {b.id, b.deleted_at},
          lock: "FOR NO KEY UPDATE"
      )

    if length(rows) == length(ids) and
         (allow_archived or Enum.all?(rows, &match?({_, nil}, &1))),
       do: :ok,
       else: {:error, :forbidden}
  end

  defp authorize(_repo, :service, _pair, _owners, _branch_id, _creator), do: :ok
  defp authorize(_repo, :catalog, _pair, _owners, _branch_id, _creator), do: :ok

  defp authorize(repo, staff, pair, owners, branch_id, creator) do
    staff_id = if is_map(staff), do: Map.get(staff, :id), else: staff

    staff =
      case Ecto.UUID.cast(staff_id) do
        {:ok, id} ->
          repo.one(from s in Staff, where: s.id == ^id and is_nil(s.deleted_at))
          |> case do
            nil -> nil
            row -> repo.preload(row, [:role, :branches])
          end

        _ ->
          nil
      end

    permission =
      case pair.type do
        :category -> "categories.update"
        :product -> "products.update"
        :stock -> "stocks.update"
      end

    ids = Enum.uniq([branch_id | owners])

    cond do
      creator ->
        create_permission = String.replace_suffix(permission, ".update", ".create")
        Identity.authorize(staff, create_permission, branch_id)

      owners == [] and not Identity.can?(staff, "admin") ->
        {:error, :forbidden}

      Enum.all?(ids, &(Identity.authorize(staff, permission, &1) == :ok)) ->
        :ok

      true ->
        {:error, :forbidden}
    end
  end

  defp current(repo, type, branch_id, target_id) do
    locked =
      from er in edge(type, branch_id, target_id),
        lock: "FOR UPDATE",
        select:
          {struct(er, ^@row_fields),
           fragment("CASE WHEN jsonb_typeof(?) = 'object' THEN ? END", er.payload, er.payload)}

    case repo.one(locked) do
      nil -> {:ok, :absent}
      {row, payload} when is_map(payload) -> {:ok, relix_row(%{row | payload: payload})}
      _ -> {:error, :invalid_reply}
    end
  end

  defp perform(_repo, _pair, intent, %{action: :unchanged, current: current} = plan) do
    row = if current == :absent, do: nil, else: current
    result = if is_nil(row), do: {0, nil}, else: row.stored
    {:ok, evidence(intent, :unchanged, row), result, plan}
  end

  defp perform(repo, pair, intent, %{action: :insert, payload: payload} = plan) do
    {:branch, branch_id} = intent.from
    {_, target_id} = intent.to
    type = Macro.camelize(to_string(pair.type))

    changeset =
      EntityRelation.changeset(%EntityRelation{}, %{
        from_entity_type: "Branch",
        from_id: branch_id,
        to_entity_type: type,
        to_id: target_id,
        payload: payload
      })

    case repo.insert(changeset, mode: :savepoint, returning: true) do
      {:ok, row} ->
        confirm_write(repo, type, branch_id, target_id, intent, :created, row, plan)

      {:error, %Changeset{} = failed} ->
        if edge_conflict?(failed) do
          with {:ok, winner} when winner != :absent <- current(repo, type, branch_id, target_id),
               {:ok, replanned} <- Direct.plan(intent, winner) do
            perform(repo, pair, intent, replanned)
          else
            _ -> {:error, :conflict}
          end
        else
          {:error, failed}
        end
    end
  end

  defp perform(repo, pair, intent, %{action: :update, payload: payload} = plan) do
    {:branch, branch_id} = intent.from
    {_, target_id} = intent.to
    type = Macro.camelize(to_string(pair.type))

    case repo.one(edge(type, branch_id, target_id)) do
      nil ->
        {:error, :conflict}

      row ->
        with {:ok, saved} <- repo.update(Changeset.change(row, payload: payload), returning: true) do
          confirm_write(repo, type, branch_id, target_id, intent, :updated, saved, plan)
        end
    end
  end

  defp perform(repo, pair, intent, %{action: :delete} = plan) do
    {:branch, branch_id} = intent.from
    {_, target_id} = intent.to
    type = Macro.camelize(to_string(pair.type))

    case repo.delete_all(from er in edge(type, branch_id, target_id), select: er) do
      {1,
       [
         %EntityRelation{
           from_entity_type: "Branch",
           from_id: ^branch_id,
           to_entity_type: ^type,
           to_id: ^target_id
         } = deleted
       ]} ->
        {:ok, evidence(intent, :removed, relix_row(deleted)), {1, nil}, plan}

      _ ->
        {:error, :invalid_reply}
    end
  end

  defp confirm_write(repo, type, branch_id, target_id, intent, status, returned, plan) do
    case current(repo, type, branch_id, target_id) do
      {:ok, %{stored: actual} = row} ->
        fields = [
          :id,
          :from_entity_type,
          :from_id,
          :to_entity_type,
          :to_id,
          :payload,
          :inserted_at,
          :updated_at
        ]

        if Map.take(actual, fields) == Map.take(returned, fields),
          do: {:ok, evidence(intent, status, row), actual, plan},
          else: {:error, :invalid_reply}

      _ ->
        {:error, :invalid_reply}
    end
  end

  defp evidence(intent, status, row),
    do: %{from: intent.from, to: intent.to, status: status, relation: row}

  defp relix_row(row),
    do: %{
      id: row.id,
      from: {:branch, row.from_id},
      to: {Ownership.pair(row.to_entity_type).type, row.to_id},
      metadata: row.payload,
      inserted_at: row.inserted_at,
      updated_at: row.updated_at,
      stored: row
    }

  defp edge(type, branch_id, target_id),
    do:
      from(er in EntityRelation,
        where: er.from_entity_type == "Branch" and er.from_id == ^branch_id,
        where: er.to_entity_type == ^type and er.to_id == ^target_id
      )

  defp edge_conflict?(%Changeset{errors: [{_, {_, opts}}]}),
    do: opts[:constraint] == :unique and opts[:constraint_name] == "entity_relations_unique_index"

  defp edge_conflict?(_), do: false
end
