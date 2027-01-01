defmodule Delivest.Net.Stops do
  import Ecto.Query

  alias Delivest.{Audit, Identity, Relations, Repo}
  alias Delivest.Identity.Branch
  alias Delivest.Net.{BranchScope, Product, ProductStop, Products, StopPeriod}

  @cache :stop_cache
  @ttl :timer.seconds(60)

  def stopped_ids(branch_id, now \\ DateTime.utc_now()) do
    for stop <- cached(branch_id),
        StopPeriod.active?(stop, now),
        into: MapSet.new(),
        do: stop.product_id
  end

  def stopped?(branch_id, product_id, now \\ DateTime.utc_now()),
    do: branch_id |> stopped_ids(now) |> MapSet.member?(product_id)

  def ensure_available(branch_id, product_ids) do
    if MapSet.disjoint?(stopped_ids(branch_id), MapSet.new(product_ids)),
      do: {:ok, :available},
      else: {:error, :product_unavailable}
  end

  def by_product(branch_id, now \\ DateTime.utc_now()) do
    branch_id
    |> active_query(now)
    |> preload(:staff)
    |> Repo.all()
    |> Enum.group_by(& &1.product_id)
  end

  def selection(stops_by_product) do
    MapSet.new(List.flatten(Map.values(stops_by_product)), &stop_revision/1)
  end

  def selected_ids(selection), do: selection |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

  def stop(staff, branch_id, %Product{id: id}, period), do: stop(staff, branch_id, id, period)

  def stop(staff, branch_id, product_id, period) when period in [:today, :until_resumed] do
    case change_manual(staff, branch_id, product_id, &insert_manual(&1, branch_id, &2, period)) do
      {:ok, {staff, product, stop}} ->
        changed(branch_id)

        Audit.record(staff, "product.stopped", product,
          branch_id: branch_id,
          metadata: %{until: stop.until}
        )

        {:ok, stop}

      error ->
        error
    end
  end

  def resume(staff, branch_id, %Product{id: id}), do: resume(staff, branch_id, id)

  def resume(staff, branch_id, product_id) do
    case change_manual(staff, branch_id, product_id, fn _staff, product ->
           delete_manual(branch_id, product.id)
           {:ok, product}
         end) do
      {:ok, {staff, product, _}} ->
        changed(branch_id)
        Audit.record(staff, "product.resumed", product, branch_id: branch_id)
        {:ok, product}

      error ->
        error
    end
  end

  defp change_manual(staff, branch_id, product_id, change) do
    Repo.transaction(fn ->
      with :ok <- lock_branch(branch_id),
           staff = Identity.fresh_staff(staff),
           :ok <- Identity.authorize(staff, "stops.update", branch_id),
           {:ok, product} <- BranchScope.fetch(Product, branch_id, product_id),
           {:ok, result} <- change.(staff, product) do
        {staff, product, result}
      else
        {:error, :not_found} -> Repo.rollback(:forbidden)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc "Replaces the manual selection while leaving integrated stop records intact."
  def replace_manual(staff, branch_id, %MapSet{} = original, desired_ids)
      when is_list(desired_ids) do
    Repo.transaction(fn ->
      with :ok <- lock_branch(branch_id),
           staff = Identity.fresh_staff(staff),
           :ok <- Identity.authorize(staff, "stops.update", branch_id),
           :ok <- check_selection(branch_id, original) do
        {staff, replace_selection(staff, branch_id, original, MapSet.new(desired_ids))}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {_staff, {[], []}}} ->
        {:ok, :unchanged}

      {:ok, {staff, {added, removed}}} ->
        changed(branch_id)

        Enum.each(
          added,
          &Audit.record(staff, "product.stopped", &1,
            branch_id: branch_id,
            metadata: %{until: nil}
          )
        )

        Enum.each(removed, &Audit.record(staff, "product.resumed", &1, branch_id: branch_id))
        {:ok, :updated}

      error ->
        error
    end
  end

  defp check_selection(branch_id, original) do
    current =
      branch_id
      |> active_query(DateTime.utc_now())
      |> select([s], {s.product_id, s.source, s.until})
      |> Repo.all()
      |> MapSet.new()

    if current == original, do: :ok, else: {:error, :conflict}
  end

  defp replace_selection(staff, branch_id, original, desired) do
    active = Products.list_branch_products(branch_id) |> Map.new(&{&1.id, &1})
    current = MapSet.new(selected_ids(original))

    unless MapSet.subset?(desired, MapSet.union(current, MapSet.new(Map.keys(active)))) do
      Repo.rollback(:invalid_products)
    end

    added =
      for id <- MapSet.difference(desired, current) do
        product = Map.fetch!(active, id)

        case insert_manual(staff, branch_id, product, :until_resumed) do
          {:ok, _} -> product
          {:error, reason} -> Repo.rollback(reason)
        end
      end

    manual_source = ProductStop.manual()

    removed =
      for {id, ^manual_source, _} <- original,
          not MapSet.member?(desired, id),
          Map.has_key?(active, id) do
        delete_manual(branch_id, id)
        Map.fetch!(active, id)
      end

    {added, removed}
  end

  defp stop_revision(stop), do: {stop.product_id, stop.source, stop.until}

  defp lock_branch(branch_id) do
    with {:ok, id} <- Ecto.UUID.cast(branch_id),
         true <- Repo.exists?(from(b in Branch, where: b.id == ^id and is_nil(b.deleted_at))) do
      # Serialize manual and integrated stop writers without taking the catalog's branch row lock.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "product-stops:" <> id
      ])

      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp insert_manual(staff, branch_id, product, period) do
    %ProductStop{
      product_id: product.id,
      branch_id: branch_id,
      source: ProductStop.manual(),
      until: StopPeriod.until(period, DateTime.utc_now(), branch_id),
      staff_id: staff.id
    }
    |> Repo.insert(
      on_conflict: {:replace, [:until, :staff_id, :updated_at]},
      conflict_target: [:branch_id, :product_id, :source],
      returning: true
    )
  end

  defp delete_manual(branch_id, product_id) do
    from(s in ProductStop,
      where:
        s.branch_id == ^branch_id and s.product_id == ^product_id and
          s.source == ^ProductStop.manual()
    )
    |> Repo.delete_all()
  end

  def replace_external(branch_id, source, product_ids) do
    product_ids = MapSet.new(product_ids)
    do_replace_external(branch_id, source, product_ids)
  end

  defp do_replace_external(branch_id, source, product_ids) do
    Repo.transaction(fn ->
      with :ok <- lock_branch(branch_id),
           :ok <- validate_products(branch_id, product_ids) do
        current =
          branch_id
          |> source_query(source)
          |> select([s], s.product_id)
          |> Repo.all()
          |> MapSet.new()

        added = MapSet.difference(product_ids, current)
        removed = MapSet.difference(current, product_ids)

        branch_id
        |> source_query(source)
        |> where([s], s.product_id in ^MapSet.to_list(removed))
        |> Repo.delete_all()

        Repo.insert_all(ProductStop, Enum.map(added, &external_row(branch_id, source, &1)),
          on_conflict: :nothing,
          conflict_target: [:branch_id, :product_id, :source]
        )

        MapSet.size(added) + MapSet.size(removed) > 0
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> tap(fn
      {:ok, true} -> changed(branch_id)
      _ -> :ok
    end)
  end

  defp validate_products(branch_id, product_ids) do
    ids = MapSet.to_list(product_ids)

    if ids == [] do
      :ok
    else
      validate_nonempty_products(branch_id, ids, product_ids)
    end
  end

  defp validate_nonempty_products(branch_id, ids, product_ids) do
    if Enum.all?(ids, &(Relations.uuid(&1) == {:ok, &1})) do
      found =
        from(product in Product,
          where:
            product.id in ^ids and
              product.id in subquery(Relations.branch_targets_query("Product", [branch_id])),
          select: product.id
        )
        |> Repo.all()
        |> MapSet.new()

      if found == product_ids, do: :ok, else: {:error, :invalid_product_branch}
    else
      {:error, :invalid_product_branch}
    end
  end

  defp external_row(branch_id, source, product_id) do
    now = DateTime.utc_now(:second)

    %{
      id: Ecto.UUID.generate(),
      product_id: product_id,
      branch_id: branch_id,
      source: to_string(source),
      inserted_at: now,
      updated_at: now
    }
  end

  defp active_query(branch_id, now) do
    from(s in ProductStop,
      where: s.branch_id == ^branch_id and (is_nil(s.until) or s.until > ^now)
    )
  end

  defp source_query(branch_id, source) do
    from(s in ProductStop, where: s.branch_id == ^branch_id and s.source == ^to_string(source))
  end

  defp cached(branch_id) do
    result =
      try do
        Cachex.fetch(@cache, branch_id, &{:commit, load(&1), expire: @ttl})
      catch
        :exit, _ -> {:error, :cache_unavailable}
      end

    case result do
      {:ok, stops} -> stops
      {:commit, stops} -> stops
      {:error, _reason} -> load(branch_id)
    end
  end

  defp load(branch_id) do
    from(s in ProductStop,
      where: s.branch_id == ^branch_id,
      select: %{product_id: s.product_id, until: s.until}
    )
    |> Repo.all()
  end

  defp changed(branch_id) do
    Repo.after_commit(
      :stop_invalidation,
      MapSet.new([branch_id]),
      &MapSet.union/2,
      fn branch_ids -> Enum.each(branch_ids, &publish_change/1) end
    )
  end

  defp publish_change(branch_id) do
    try do
      Cachex.del(@cache, branch_id)
    catch
      :exit, _ -> :ok
    end

    Phoenix.PubSub.broadcast(Delivest.PubSub, "branch_products:#{branch_id}", :stops_changed)
    Application.fetch_env!(:delivest, :stops_channels).stops_changed(branch_id)
  end
end
