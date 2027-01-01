defmodule Delivest.Identity.Branches do
  import Ecto.Query
  require Logger
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Repo
  alias Delivest.Identity.Access
  alias Delivest.Audit
  alias Delivest.Oms.Kitchen.ReplanBranchWorker

  @integrations [
    "crm",
    "channels",
    "yandex_delivery",
    "ycart_settings",
    "vk_ads",
    "fiscal",
    "printing",
    :crm,
    :channels,
    :yandex_delivery,
    :ycart_settings,
    :vk_ads,
    :fiscal,
    :printing
  ]
  @branch_info_fields ~w(address city latitude longitude phone_number delivery_time manual_rating timezone working_hours vk_url whatsapp_url instagram_url fulfillment kitchen maintenance_enabled)
  @timing_fields ~w(mode travel_minutes kitchen_minutes packing_minutes category_minutes product_minutes)

  @doc "Store validated branch information inside a snapshot import transaction."
  def snapshot_put_info(branch_id, attrs, special_hours \\ :preserve) do
    if not Repo.in_transaction?(),
      do: raise(ArgumentError, "snapshot branch requires a transaction")

    current = Repo.get_by(BranchInfo, branch_id: branch_id) || %BranchInfo{branch_id: branch_id}
    changes = BranchInfo.changeset(current, attrs)

    changes =
      if special_hours == :preserve,
        do: changes,
        else: Ecto.Changeset.put_change(changes, :special_hours, special_hours)

    Repo.insert_or_update(changes)
  end

  def snapshot_save_branch(%Ecto.Changeset{data: %Branch{}} = changeset) do
    if not Repo.in_transaction?(),
      do: raise(ArgumentError, "snapshot branch requires a transaction")

    Repo.insert_or_update(changeset)
  end

  @spec list_branch_for_staff(Delivest.Identity.Staff.t(), keyword()) :: [Branch.t()]
  def list_branch_for_staff(staff, opts \\ []) do
    current = Access.fresh_staff(staff)
    permissions = if current && current.role, do: current.role.permissions || [], else: []

    Branch
    |> where([b], is_nil(b.deleted_at))
    |> then(fn query ->
      cond do
        "admin" in permissions ->
          query

        true ->
          branch_ids = Enum.map((current && current.branches) || [], & &1.id)
          where(query, [b], b.id in ^branch_ids)
      end
    end)
    |> maybe_navigation_preload(opts[:preload])
    |> Repo.all()
  end

  def reload_branch_for_staff(staff, branch_id) do
    with :ok <- Access.authorize(Access.fresh_staff(staff), "branches.read", branch_id),
         {:ok, id} <- Ecto.UUID.cast(branch_id),
         %Branch{} = branch <-
           Repo.one(from(b in Branch, where: b.id == ^id and is_nil(b.deleted_at))) do
      {:ok, Repo.preload(branch, :info)}
    else
      nil -> {:error, :not_found}
      {:error, :forbidden} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp authorize_branch(staff, permission, branch_id) do
    case Access.authorize_all(staff, permission, [branch_id]) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp reauthorize(staff, permission, %Branch{id: id}) do
    case Access.authorize_all(staff, permission, [id], :after_lock) do
      {:ok, _} -> {:ok, :authorized}
      error -> error
    end
  end

  defp maybe_navigation_preload(query, :info) do
    query
    |> join(:left, [b], info in assoc(b, :info))
    |> preload([b, info], info: info)
  end

  defp maybe_navigation_preload(query, preload), do: maybe_preload_query(query, preload)

  def list_branches(opts \\ []) do
    Branch
    |> where([b], is_nil(b.deleted_at) and b.is_active == true)
    |> maybe_preload_query(opts[:preload])
    |> Repo.all()
  end

  def list_franchise_branches(opts \\ []) do
    Branch
    |> where([b], is_nil(b.deleted_at))
    |> maybe_preload_query(opts[:preload])
    |> Repo.all()
  end

  defp maybe_preload_query(query, nil), do: query
  defp maybe_preload_query(query, preloads), do: preload(query, ^preloads)

  @spec get_branch(binary()) :: {:ok, Branch.t()} | {:error, :not_found}
  def get_branch(id, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [])

    if Repo.in_transaction?() do
      case Cachex.get(:branch_cache, id) do
        {:ok, %Branch{} = branch} -> {:ok, maybe_preload_branch(branch, opts)}
        _ -> fetch_from_db_without_cache(id, opts)
      end
    else
      case Cachex.get(:branch_cache, id) do
        {:ok, nil} -> fetch_from_db_and_cache(id, opts)
        {:ok, %Branch{} = branch} -> ensure_preloaded_and_cached(branch, preloads, id, opts)
        _ -> {:error, :not_found}
      end
    end
  end

  defp fetch_from_db_without_cache(id, opts) do
    case fetch_not_deleted(id) do
      nil -> {:error, :not_found}
      branch -> {:ok, maybe_preload_branch(branch, opts)}
    end
  end

  @spec get_branch_by_slug(binary(), keyword()) :: {:ok, Branch.t()} | {:error, :not_found}
  def get_branch_by_slug(slug, opts \\ []) do
    slug_cache_key = "slug:#{slug}"

    case Cachex.get(:branch_cache, slug_cache_key) do
      {:ok, branch_id} when is_binary(branch_id) ->
        get_branch(branch_id, opts)

      _ ->
        query = from(b in Branch, where: b.slug == ^slug and is_nil(b.deleted_at), select: b.id)

        case Repo.one(query) do
          nil ->
            {:error, :not_found}

          branch_id ->
            Cachex.put(:branch_cache, slug_cache_key, branch_id, expire: :timer.hours(24))

            get_branch(branch_id, opts)
        end
    end
  end

  def update_branch(staff, %Branch{} = branch, branch_attrs, info_attrs, opts \\ []) do
    staff
    |> do_update_branch(
      "branches.update",
      branch,
      branch_attrs,
      take_fields(info_attrs, @branch_info_fields),
      opts
    )
    |> Audit.track(staff, "branch.updated")
  end

  def update_integrations(staff, %Branch{} = branch, info_attrs) do
    staff
    |> do_update_branch("integrations.update", branch, %{}, Map.take(info_attrs, @integrations))
    |> Audit.track(staff, "branch.updated")
  end

  def get_branch_by_board_token(token) when is_binary(token) and token != "" do
    Branch
    |> join(:inner, [b], i in assoc(b, :info))
    |> where([b, i], i.board_token == ^token and is_nil(b.deleted_at))
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      branch -> {:ok, branch}
    end
  end

  def get_branch_by_board_token(_token), do: {:error, :not_found}

  def reset_board_token(staff, %Branch{} = branch) do
    staff
    |> do_reset_board_token(branch)
    |> Audit.track(staff, "branch.updated")
  end

  defp do_reset_board_token(staff, %Branch{} = branch) do
    with_locked_branch_access(staff, "branches.update", branch, fn current ->
      current = Repo.preload(current, :info, force: true)

      (current.info || Ecto.build_assoc(current, :info))
      |> BranchInfo.board_token_changeset(new_board_token())
      |> Repo.insert_or_update()
      |> case do
        {:ok, info} -> {:ok, %{current | info: info}}
        {:error, changeset} -> {:error, changeset}
      end
    end)
  end

  defp with_locked_branch_access(staff, permission, %Branch{id: id}, operation) do
    with :ok <- authorize_branch(staff, permission, id) do
      Repo.transaction(fn ->
        current =
          Repo.one(
            from(b in Branch, where: b.id == ^id and is_nil(b.deleted_at), lock: "FOR UPDATE")
          )

        with %Branch{} <- current,
             {:ok, _} <- Access.authorize_all(staff, permission, [id], :after_lock),
             {:ok, result} <- operation.(current) do
          result
        else
          nil -> Repo.rollback(:forbidden)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  @time ~r/^([01]\d|2[0-3]):[0-5]\d$/

  def set_special_day(staff, %Branch{} = branch, %Date{} = date, attrs) do
    set_special_day(staff, branch, date, attrs, true)
  end

  defp set_special_day(staff, branch, date, attrs, invalidate?) do
    with {:ok, day} <- special_day(attrs) do
      staff
      |> update_special_hours(
        branch,
        fn hours -> Map.put(hours, Date.to_iso8601(date), day) end,
        invalidate?
      )
      |> Audit.track(staff, "branch.updated")
    end
  end

  @doc "Top-level bulk update; do not nest in another transaction because invalidation follows this commit."
  def set_special_day_many(staff, %Branch{} = branch, selected_ids, date, attrs)
      when is_list(selected_ids) and is_binary(date) do
    accessible = list_branch_for_staff(staff)
    ids = Enum.map(accessible, & &1.id)

    with true <- branch.id in ids and Enum.all?(selected_ids, &(&1 in ids)),
         {:ok, _} <- Access.authorize_all(staff, "branches.update", [branch.id | selected_ids]),
         {:ok, parsed_date} <- Date.from_iso8601(date) do
      targets = [
        branch | Enum.filter(accessible, &(&1.id in selected_ids and &1.id != branch.id))
      ]

      result =
        Repo.transaction(fn ->
          lock_and_authorize_targets!(staff, targets)

          Enum.reduce(targets, nil, fn target, first ->
            case set_special_day(staff, target, parsed_date, attrs, false) do
              {:ok, updated} -> first || updated
              {:error, reason} -> Repo.rollback(reason)
            end
          end)
        end)

      if match?({:ok, _}, result), do: Enum.each(targets, &Cachex.del(:branch_cache, &1.id))
      result
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def set_special_day_many(_staff, _branch, _selected_ids, _date, _attrs),
    do: {:error, :forbidden}

  defp lock_and_authorize_targets!(staff, targets) do
    target_ids = Enum.map(targets, & &1.id)
    Repo.all(from(b in Branch, where: b.id in ^target_ids, order_by: b.id, lock: "FOR UPDATE"))

    case Access.authorize_all(staff, "branches.update", target_ids, :after_lock) do
      {:ok, _} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  def remove_special_day(staff, %Branch{} = branch, %Date{} = date) do
    staff
    |> update_special_hours(branch, &Map.delete(&1, Date.to_iso8601(date)))
    |> Audit.track(staff, "branch.updated")
  end

  defp special_day(%{"enabled" => false}),
    do: {:ok, %{"enabled" => false, "open" => nil, "close" => nil}}

  defp special_day(%{"enabled" => true, "open" => open, "close" => close} = attrs)
       when is_binary(open) and is_binary(close) do
    cutoff = attrs["order_until"]

    if open =~ @time and close =~ @time and
         (cutoff in [nil, ""] or BranchInfo.order_cutoff?(cutoff)) do
      day = %{"enabled" => true, "open" => open, "close" => close}
      day = if cutoff in [nil, ""], do: day, else: Map.put(day, "order_until", cutoff)
      {:ok, day}
    else
      {:error, :invalid_time}
    end
  end

  defp special_day(_attrs), do: {:error, :invalid_time}

  defp update_special_hours(staff, %Branch{} = branch, change, invalidate? \\ true) do
    result =
      with_locked_branch_access(staff, "branches.update", branch, fn current ->
        current = Repo.preload(current, :info, force: true)
        info = current.info || Ecto.build_assoc(current, :info)
        today = Delivest.LocalTime.today(Delivest.LocalTime.timezone(current.id))

        hours =
          (info.special_hours || %{})
          |> change.()
          |> Map.filter(fn {date, _day} ->
            Date.compare(Date.from_iso8601!(date), today) != :lt
          end)

        info
        |> BranchInfo.special_hours_changeset(hours)
        |> Repo.insert_or_update()
        |> case do
          {:ok, info} -> {:ok, %{current | info: info}}
          {:error, changeset} -> {:error, changeset}
        end
      end)

    if invalidate? and match?({:ok, _}, result), do: Cachex.del(:branch_cache, branch.id)
    result
  end

  defp new_board_token, do: 18 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  def update_couriers(staff, %Branch{} = branch, attrs) do
    staff
    |> do_update_branch("delivery.update", branch, %{}, %{"couriers" => attrs})
    |> Audit.track(staff, "branch.updated")
  end

  def update_payments(staff, %Branch{} = branch, attrs) do
    staff
    |> do_update_branch("finance.update", branch, %{}, %{"payments" => attrs})
    |> Audit.track(staff, "branch.updated")
  end

  def update_loyalty(staff, %Branch{} = branch, attrs) do
    staff
    |> do_update_branch("promotions.update", branch, %{}, %{"loyalty" => attrs})
    |> Audit.track(staff, "branch.updated")
  end

  # The branch row serializes all section writers. Always reload the info after
  # acquiring it so an independent section patch cannot overwrite its neighbour.
  def update_intake(staff, %Branch{} = branch, attrs_for_info)
      when is_function(attrs_for_info, 1) do
    with_locked_branch_access(staff, "orders.update", branch, fn current ->
      patch_intake(current, attrs_for_info)
    end)
  end

  def update_intake_many(staff, %Branch{} = branch, selected_ids, action, attrs_for_info)
      when is_list(selected_ids) and action in ["intake.paused", "intake.load_started"] and
             is_function(attrs_for_info, 1) do
    accessible = list_branch_for_staff(staff)
    ids = Enum.map(accessible, & &1.id)
    target_ids = Enum.uniq([branch.id | selected_ids]) |> Enum.sort()

    with true <- Enum.all?(target_ids, &(&1 in ids)),
         {:ok, _} <- Access.authorize_all(staff, "orders.update", target_ids) do
      Repo.transaction(fn ->
        targets =
          Repo.all(
            from(b in Branch,
              where: b.id in ^target_ids and is_nil(b.deleted_at),
              order_by: b.id,
              lock: "FOR UPDATE"
            )
          )

        if length(targets) != length(target_ids), do: Repo.rollback(:forbidden)

        case Access.authorize_all(staff, "orders.update", target_ids, :after_lock) do
          {:ok, _} -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end

        Enum.map(targets, fn target ->
          case patch_intake(target, attrs_for_info) do
            {:ok, {updated, attrs}} ->
              metadata = Map.new(attrs, fn {k, v} -> {k, to_string(v)} end)

              case Audit.record(staff, action, updated, metadata: metadata, publish: false) do
                {:ok, event} -> {updated, event}
                {:error, reason} -> Repo.rollback(reason)
              end

            {:error, reason} ->
              Repo.rollback(reason)
          end
        end)
      end)
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def update_intake_many(_staff, _branch, _selected_ids, _action, _attrs_for_info),
    do: {:error, :forbidden}

  defp patch_intake(branch, attrs_for_info) do
    current =
      Repo.one(from(i in BranchInfo, where: i.branch_id == ^branch.id, lock: "FOR UPDATE"))

    case current do
      %BranchInfo{} = info ->
        attrs = attrs_for_info.(info)

        info
        |> BranchInfo.changeset(%{intake: attrs})
        |> Repo.update()
        |> case do
          {:ok, updated} -> {:ok, {%{branch | info: updated}, attrs}}
          error -> error
        end

      nil ->
        {:error, :not_found}
    end
  end

  def update_timing(
        staff,
        branch_id,
        timing_attrs,
        fixed_minutes,
        permission,
        baseline_current?,
        validate
      )
      when is_binary(branch_id) and permission in ["branches.update", "delivery.update"] and
             is_map(timing_attrs) and
             is_function(baseline_current?, 1) and is_function(validate, 1) do
    branch = %Branch{id: branch_id}

    allowed =
      if permission == "delivery.update", do: ~w(mode travel_minutes), else: @timing_fields

    with true <- Enum.all?(Map.keys(timing_attrs), &(&1 in allowed)),
         :ok <- authorize_timing_travel(staff, branch.id, timing_attrs, permission) do
      with_locked_branch_access(staff, permission, branch, fn current ->
        info =
          Repo.one(from(i in BranchInfo, where: i.branch_id == ^current.id, lock: "FOR UPDATE")) ||
            %BranchInfo{branch_id: current.id}

        cond do
          Map.has_key?(timing_attrs, "travel_minutes") and permission == "branches.update" and
              authorize_branch(staff, "delivery.update", current.id) != :ok ->
            {:error, :forbidden}

          not baseline_current?.(info) ->
            {:error, :stale}

          true ->
            validate.(timing_attrs)
            changes = %{"timing" => timing_attrs}

            changes =
              if fixed_minutes == :unchanged,
                do: changes,
                else: Map.put(changes, "delivery_time", fixed_minutes)

            case info |> BranchInfo.changeset(changes) |> Repo.insert_or_update() do
              {:ok, updated} -> {:ok, %{current | info: updated}}
              error -> error
            end
        end
      end)
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  defp authorize_timing_travel(staff, id, attrs, "branches.update") do
    if Map.has_key?(attrs, "travel_minutes"),
      do: authorize_branch(staff, "delivery.update", id),
      else: :ok
  end

  defp authorize_timing_travel(_staff, _id, _attrs, _permission), do: :ok

  defp take_fields(attrs, fields) when is_map(attrs) do
    Enum.reduce(fields, %{}, fn field, selected ->
      atom = String.to_existing_atom(field)

      cond do
        Map.has_key?(attrs, field) -> Map.put(selected, field, Map.fetch!(attrs, field))
        Map.has_key?(attrs, atom) -> Map.put(selected, field, Map.fetch!(attrs, atom))
        true -> selected
      end
    end)
  end

  defp do_update_branch(
         staff,
         permission,
         %Branch{} = branch,
         branch_attrs,
         info_attrs,
         opts \\ []
       ) do
    with :ok <- authorize_branch(staff, permission, branch.id) do
      branch = Repo.preload(branch, :info)

      Ecto.Multi.new()
      |> Ecto.Multi.run(:maintenance_lock, fn repo, _ ->
        if Map.has_key?(info_attrs, :maintenance_enabled) or
             Map.has_key?(info_attrs, "maintenance_enabled") do
          Delivest.Storefront.Maintenance.lock_branch(repo, branch.id)
        end

        {:ok, :locked}
      end)
      |> Ecto.Multi.run(:check_baseline, fn repo, _changes ->
        check_branch_baseline(repo, branch.id, opts[:expected])
      end)
      |> Ecto.Multi.run(:current_access, fn _repo, _changes ->
        reauthorize(staff, permission, branch)
      end)
      |> Ecto.Multi.run(:current_info, fn repo, _ ->
        {:ok, repo.one(from(i in BranchInfo, where: i.branch_id == ^branch.id))}
      end)
      |> Ecto.Multi.update(:branch, Branch.changeset(branch, branch_attrs))
      |> Ecto.Multi.run(:info, fn repo, %{current_info: current_info} ->
        upsert_branch_info(repo, %{branch | info: current_info}, info_attrs)
      end)
      |> Ecto.Multi.run(:kitchen_replan, fn _repo,
                                            %{
                                              branch: updated_branch,
                                              info: info,
                                              current_info: current_info
                                            } ->
        updated = %{updated_branch | info: info}

        if kitchen_changed?(%{branch | info: current_info}, updated) do
          %{branch_id: updated.id}
          |> ReplanBranchWorker.new()
          |> Oban.insert()
        else
          {:ok, :unchanged}
        end
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{branch: updated_branch, info: updates_info, current_info: current_info}} ->
          Cachex.clear(:branch_cache)
          updated = %{updated_branch | info: updates_info}
          Delivest.Oms.Kitchen.notify_availability(updated.id)

          if ((current_info && current_info.maintenance_enabled) || false) !=
               updates_info.maintenance_enabled do
            Audit.record(staff, "storefront.maintenance_changed", updated,
              branch_id: updated.id,
              metadata: %{"scope" => "branch", "enabled" => updates_info.maintenance_enabled}
            )
          end

          Phoenix.PubSub.broadcast(
            Delivest.PubSub,
            "analytics:visibility",
            :analytics_visibility_changed
          )

          {:ok, updated}

        {:error, :kitchen_replan, reason, _changes} ->
          Logger.error(
            "could not queue kitchen replan for branch #{branch.id}: #{inspect(reason)}"
          )

          {:error, :kitchen_replan, :enqueue_failed}

        {:error, :check_baseline, :conflict, _changes} ->
          {:error, :conflict}

        {:error, :check_baseline, :forbidden, _changes} ->
          {:error, :forbidden}

        {:error, :current_access, :forbidden, _changes} ->
          {:error, :forbidden}

        {:error, failed_operation, changeset, _changes} ->
          {:error, failed_operation, changeset}
      end
    end
  end

  defp check_branch_baseline(repo, branch_id, nil), do: lock_current_branch(repo, branch_id)

  defp check_branch_baseline(repo, branch_id, {%Branch{} = baseline, baseline_info}) do
    current_branch = repo.one(from(b in Branch, where: b.id == ^branch_id, lock: "FOR UPDATE"))

    current_info =
      repo.one(from(i in BranchInfo, where: i.branch_id == ^branch_id, lock: "FOR UPDATE"))

    branch_fields = [:name, :slug, :code, :is_active]

    info_fields = [
      :address,
      :city,
      :latitude,
      :longitude,
      :phone_number,
      :delivery_time,
      :manual_rating,
      :timezone,
      :working_hours,
      :vk_url,
      :whatsapp_url,
      :instagram_url,
      :fulfillment,
      :kitchen,
      :maintenance_enabled
    ]

    if current_branch && is_nil(current_branch.deleted_at) &&
         Map.take(current_branch, branch_fields) == Map.take(baseline, branch_fields) &&
         baseline_values(current_info, info_fields) == baseline_values(baseline_info, info_fields),
       do: {:ok, :current},
       else: {:error, :conflict}
  end

  defp lock_current_branch(repo, branch_id) do
    case repo.one(
           from(b in Branch,
             where: b.id == ^branch_id and is_nil(b.deleted_at),
             lock: "FOR UPDATE"
           )
         ) do
      %Branch{} -> {:ok, :unchecked}
      nil -> {:error, :forbidden}
    end
  end

  defp baseline_values(nil, _fields), do: nil
  defp baseline_values(value, fields), do: Map.take(value, fields)

  # Kitchen sends are planned in advance, so a branch that turned the kitchen on
  # or off, changed the lead time or switched to a CRM must replan them.
  defp kitchen_changed?(%Branch{info: %BranchInfo{} = before}, %Branch{
         info: %BranchInfo{} = after_update
       }) do
    before.kitchen != after_update.kitchen or
      Delivest.Gateway.own?(%Branch{info: before}, :kitchen) !=
        Delivest.Gateway.own?(%Branch{info: after_update}, :kitchen)
  end

  defp kitchen_changed?(_before, _after_update), do: false

  defp upsert_branch_info(repo, branch, attrs) do
    if branch.info do
      branch.info
      |> BranchInfo.changeset(attrs)
      |> repo.update()
    else
      Ecto.build_assoc(branch, :info)
      |> BranchInfo.changeset(attrs)
      |> repo.insert()
    end
  end

  def create_branch(staff, branch_attrs, info_attrs) do
    staff
    |> do_create_branch(branch_attrs, info_attrs)
    |> Audit.track(staff, "branch.created")
  end

  defp do_create_branch(staff, branch_attrs, info_attrs) do
    if Access.can?(Access.fresh_staff(staff), "branches.create") do
      Ecto.Multi.new()
      |> Ecto.Multi.insert(:branch, Branch.changeset(%Branch{}, with_code(branch_attrs)))
      |> Ecto.Multi.insert(:branch_info, fn %{branch: branch} ->
        branch
        |> Ecto.build_assoc(:info)
        |> BranchInfo.changeset(Map.drop(info_attrs, [:branch_id, "branch_id"]))
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{branch: branch, branch_info: branch_info}} ->
          {:ok, %{branch | info: branch_info}}

        {:error, failed_operation, changeset, _changes} ->
          {:error, failed_operation, changeset}
      end
    else
      {:error, :forbidden}
    end
  end

  defp with_code(attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    case attrs["code"] do
      code when is_binary(code) and code != "" -> attrs
      _blank -> Map.put(attrs, "code", free_code(attrs["slug"] || attrs["name"]))
    end
  end

  defp free_code(text) do
    base = text |> Branch.code_from() |> String.pad_trailing(2, "0")

    [base | Enum.map(2..99, &(String.slice(base, 0, 4) <> Integer.to_string(&1)))]
    |> Enum.find(base, &(not Repo.exists?(from(b in Branch, where: b.code == ^&1))))
  end

  @spec soft_delete_branch(Delivest.Identity.Staff.t(), Branch.t()) ::
          {:error, :forbidden | :confirmation_required}
  def soft_delete_branch(staff, %Branch{} = branch) do
    case authorize_branch(staff, "branches.delete", branch.id) do
      :ok -> {:error, :confirmation_required}
      {:error, :forbidden} -> {:error, :forbidden}
    end
  end

  @spec soft_delete_branch(Delivest.Identity.Staff.t(), Branch.t(), term()) ::
          {:ok, Branch.t()}
          | {:error, :forbidden | :confirmation_mismatch | :not_found}
          | {:error, atom(), term(), map()}
  def soft_delete_branch(staff, %Branch{} = branch, confirmation) do
    staff
    |> do_soft_delete_branch(branch, confirmation)
    |> Audit.track(staff, "branch.deleted", publish: not Repo.in_transaction?())
  end

  defp do_soft_delete_branch(staff, %Branch{} = branch, confirmation) do
    if authorize_branch(staff, "branches.delete", branch.id) == :ok do
      Ecto.Multi.new()
      |> Ecto.Multi.run(:verify_confirmation, fn repo, _changes ->
        current =
          repo.one(
            from(b in Branch,
              where: b.id == ^branch.id and is_nil(b.deleted_at),
              lock: "FOR UPDATE"
            )
          )

        cond do
          is_nil(current) -> {:error, :not_found}
          not is_binary(confirmation) or confirmation == "" -> {:error, :confirmation_mismatch}
          confirmation != current.name -> {:error, :confirmation_mismatch}
          true -> {:ok, current}
        end
      end)
      |> Ecto.Multi.run(:current_access, fn _repo, _changes ->
        reauthorize(staff, "branches.delete", branch)
      end)
      |> Ecto.Multi.delete_all(
        :delete_staff_branches,
        from(sb in "staff_branches", where: sb.branch_id == type(^branch.id, :binary_id))
      )
      |> Ecto.Multi.update(:soft_delete_branch, fn %{verify_confirmation: current} ->
        Ecto.Changeset.change(current, %{deleted_at: DateTime.utc_now(:second)})
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{soft_delete_branch: deleted_branch}} ->
          unless Repo.in_transaction?() do
            Cachex.del(:branch_cache, deleted_branch.id)
            Cachex.del(:branch_cache, "slug:#{deleted_branch.slug}")
          end

          {:ok, deleted_branch}

        {:error, :verify_confirmation, reason, _changes} ->
          {:error, reason}

        {:error, :current_access, :forbidden, _changes} ->
          {:error, :forbidden}

        {:error, failed_operation, reason, changes} ->
          {:error, failed_operation, reason, changes}
      end
    else
      {:error, :forbidden}
    end
  end

  defp ensure_preloaded_and_cached(branch, preloads, id, opts) do
    if needs_preload?(branch, preloads) do
      branch = maybe_preload_branch(branch, opts)
      cache_branch(id, branch)
      {:ok, branch}
    else
      {:ok, branch}
    end
  end

  defp needs_preload?(branch, preloads) do
    preloads
    |> List.wrap()
    |> Enum.any?(fn
      {assoc, _nested} -> match?(%Ecto.Association.NotLoaded{}, Map.get(branch, assoc))
      assoc -> match?(%Ecto.Association.NotLoaded{}, Map.get(branch, assoc))
    end)
  end

  defp maybe_preload_branch(branch, opts) do
    case Keyword.get(opts, :preload) do
      nil -> branch
      preloads -> Repo.preload(branch, preloads)
    end
  end

  defp fetch_from_db_and_cache(id, opts) do
    case fetch_not_deleted(id) do
      nil ->
        {:error, :not_found}

      branch ->
        branch = maybe_preload_branch(branch, opts)
        cache_branch(id, branch)
        {:ok, branch}
    end
  end

  defp fetch_not_deleted(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.one(from(b in Branch, where: b.id == ^uuid and is_nil(b.deleted_at)))
      :error -> nil
    end
  end

  @spec cache_branch(integer(), Branch.t()) ::
          {:commit, true} | {:commit, false} | {:error, term()}
  defp cache_branch(id, branch) do
    Cachex.put(:branch_cache, id, branch, expire: :timer.hours(1))
  end
end
