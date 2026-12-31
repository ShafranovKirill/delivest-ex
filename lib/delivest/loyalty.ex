defmodule Delivest.Loyalty do
  import Ecto.Query

  alias Delivest.{Audit, Features, Franchise, Gateway, Identity, Repo}
  alias Delivest.Franchise.Settings, as: FranchiseSettings
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.{BranchInfo, LoyaltySettings}
  alias Delivest.Loyalty.{Account, Entry}
  alias Delivest.Oms.Order

  @history_limit 100

  @doc """
  The accrual rate and the expiry period are set once for the whole franchise.
  """
  def policy, do: policy(Franchise.get_settings())

  def policy(%FranchiseSettings{} = settings) do
    %{
      per_rubles: settings.loyalty_per_rubles || 100,
      stars: settings.loyalty_stars || 5,
      expire_days: settings.loyalty_expire_days || 180
    }
  end

  def settings(%Branch{info: %BranchInfo{loyalty: %LoyaltySettings{} = loyalty}}),
    do: with_policy(loyalty)

  def settings(%Branch{id: id}), do: settings(id)

  def settings(branch_id) when is_binary(branch_id) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, %Branch{info: %BranchInfo{loyalty: %LoyaltySettings{} = loyalty}}} ->
        with_policy(loyalty)

      _ ->
        with_policy(%LoyaltySettings{})
    end
  end

  defp with_policy(%LoyaltySettings{} = loyalty) do
    policy = policy()

    %{
      loyalty
      | per_rubles: policy.per_rubles,
        stars: policy.stars,
        expire_days: policy.expire_days
    }
  end

  def enabled?(%Branch{} = branch),
    do:
      Features.enabled?("loyalty", {:branch, branch.id}) and settings(branch).enabled and
        Gateway.own?(branch, :loyalty)

  def enabled?(branch_id) when is_binary(branch_id) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, branch} -> enabled?(branch)
      _ -> false
    end
  end

  def shop_enabled?(branch_id),
    do: enabled?(branch_id) and settings(branch_id).shop_enabled == true

  def rewards(branch_id) do
    if shop_enabled?(branch_id) do
      Delivest.Net.list_branch_products(branch_id)
      |> Enum.filter(&(is_integer(&1.stars_price) and &1.stars_price > 0))
    else
      []
    end
  end

  def set_product(staff, branch_id, product_id, attrs) do
    with {:ok, [saved]} <- update_rewards(staff, branch_id, %{product_id => attrs}),
         do: {:ok, saved}
  end

  def set_products(staff, branch_id, products) when is_map(products) do
    with {:ok, _} <- update_rewards(staff, branch_id, products), do: {:ok, :ok}
  end

  defp update_rewards(staff, branch_id, products) do
    Repo.transaction(fn ->
      rows = Delivest.Net.SharedOwnership.lock!(Delivest.Net.Product, Map.keys(products))

      owners_by_id =
        Delivest.Net.SharedOwnership.branches_by_id("Product", Enum.map(rows, & &1.id))

      owners = Enum.map(rows, &Map.fetch!(owners_by_id, &1.id))
      ids = Enum.uniq([branch_id | List.flatten(owners)])
      Delivest.Net.SharedOwnership.lock_branches!(ids)
      actor = Identity.fresh_staff(staff)

      unless Enum.all?(owners, &(branch_id in &1)) and
               Delivest.Net.SharedOwnership.authorize(actor, "promotions.update", ids) == :ok,
             do: Repo.rollback(:forbidden)

      if rows != [] and not enabled?(branch_id), do: Repo.rollback(:points_unavailable)

      changes =
        Enum.map(rows, fn row ->
          attrs = products |> Map.fetch!(row.id) |> Map.take(["stars_price", "stars_reward"])

          with {:ok, saved} <- Repo.update(Delivest.Net.Product.changeset(row, attrs)),
               {:ok, event} <- Audit.record(actor, "product.updated", saved, publish: false) do
            {saved, event}
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)

      affected = if changes == [], do: [], else: ids
      Delivest.Net.Catalogs.bump_versions(affected)
      {changes, affected}
    end)
    |> case do
      {:ok, {changes, ids}} ->
        {saved, events} = Enum.unzip(changes)

        unless Repo.in_transaction?() do
          Delivest.Net.Catalogs.invalidate_menu_caches(ids)
          Enum.each(events, &Audit.publish/1)
        end

        {:ok, saved}

      error ->
        error
    end
  end

  def balance(client_id) do
    Repo.one(from(a in Account, where: a.client_id == ^client_id, select: a.balance)) || 0
  end

  def history(client_id, limit \\ @history_limit) do
    Repo.all(
      from(e in Entry,
        where: e.client_id == ^client_id,
        order_by: [desc: e.inserted_at, desc: e.id],
        limit: ^limit
      )
    )
  end

  def stars_for(%Order{} = order, %LoyaltySettings{} = settings) do
    base = max(order.total_amount - (order.delivery_amount || 0), 0)
    div(base, settings.per_rubles * 100) * settings.stars
  end

  defp order_stars(%Order{points_earned: points}, _settings) when is_integer(points), do: points

  defp order_stars(order, settings) do
    order = Repo.preload(order, :items)

    extra =
      Enum.reduce(order.items, 0, fn item, total ->
        if item.gift or item.stars_spent > 0,
          do: total,
          else: total + item.stars_reward * item.quantity
      end)

    stars_for(order, settings) + extra
  end

  def accrue(%Order{channel: %{}}), do: {:ok, nil}
  def accrue(%Order{crm: %{}}), do: {:ok, nil}

  def accrue(%Order{} = order) do
    settings = settings(order.branch_id)

    with true <- enabled?(order.branch_id),
         stars when stars > 0 <- order_stars(order, settings) do
      Repo.transaction(fn ->
        lock_order(order.id)
        latest = latest_accrual(order.id)
        client_id = if latest, do: latest.client_id, else: order.client_id

        if client_id do
          lock_account(client_id)
          accrue_locked(order, settings, stars, client_id, latest)
        end
      end)
    else
      _ -> {:ok, nil}
    end
  end

  defp accrue_locked(order, settings, stars, client_id, latest) do
    if latest && not reversal_exists?(order.id, latest.cycle) do
      nil
    else
      net =
        Repo.one(
          from(e in Entry,
            where: e.order_id == ^order.id and e.kind in [:accrual, :accrual_reversal],
            select: sum(e.amount)
          )
        ) || 0

      amount = max(stars - net, 0)

      if amount > 0 do
        now = DateTime.utc_now(:second)

        case insert_entry(%{
               client_id: client_id,
               branch_id: order.branch_id,
               order_id: order.id,
               kind: :accrual,
               cycle: if(latest, do: latest.cycle + 1, else: 0),
               amount: amount,
               remaining: amount,
               expires_at: DateTime.add(now, settings.expire_days, :day)
             }) do
          {:ok, entry} -> entry
          {:error, reason} -> Repo.rollback(reason)
        end
      end
    end
  end

  def spend(%Order{points_spent: stars}) when not is_integer(stars) or stars <= 0, do: {:ok, nil}
  def spend(%Order{client_id: nil}), do: {:error, :points_unavailable}

  def spend(%Order{} = order) do
    if enabled?(order.branch_id), do: spend_enabled(order), else: {:error, :points_unavailable}
  end

  defp spend_enabled(%Order{} = order) do
    Repo.transaction(fn ->
      lock_order(order.id)

      case find_entry(order.id, :redeem) do
        %Entry{} = entry ->
          entry

        nil ->
          lock_account(order.client_id)

          if balance(order.client_id) < order.points_spent,
            do: Repo.rollback(:insufficient_points)

          consume(order.client_id, order.points_spent)

          case insert_entry(%{
                 client_id: order.client_id,
                 branch_id: order.branch_id,
                 order_id: order.id,
                 kind: :redeem,
                 amount: -order.points_spent
               }) do
            {:ok, entry} -> entry
            {:error, reason} -> Repo.rollback(reason)
          end
      end
    end)
  end

  def refund(%Order{points_spent: stars}) when not is_integer(stars) or stars <= 0,
    do: {:ok, nil}

  def refund(%Order{} = order) do
    Repo.transaction(fn ->
      lock_order(order.id)

      case find_entry(order.id, :redeem) do
        %Entry{} = redeem ->
          lock_account(redeem.client_id)

          if entry_exists?(order.id, :refund) do
            nil
          else
            amount = -redeem.amount

            case insert_entry(%{
                   client_id: redeem.client_id,
                   branch_id: redeem.branch_id,
                   order_id: order.id,
                   kind: :refund,
                   amount: amount,
                   remaining: amount,
                   expires_at:
                     DateTime.add(
                       DateTime.utc_now(:second),
                       settings(redeem.branch_id).expire_days,
                       :day
                     )
                 }) do
              {:ok, entry} -> entry
              {:error, reason} -> Repo.rollback(reason)
            end
          end

        nil ->
          nil
      end
    end)
  end

  def reverse(%Order{} = order) do
    Repo.transaction(fn ->
      lock_order(order.id)
      accrual = latest_accrual(order.id)

      if accrual && not reversal_exists?(order.id, accrual.cycle) do
        lock_account(accrual.client_id)
        taken = min(accrual.amount, balance(accrual.client_id))

        Repo.update_all(from(e in Entry, where: e.id == ^accrual.id), set: [remaining: 0])

        case insert_entry(%{
               client_id: accrual.client_id,
               branch_id: accrual.branch_id,
               order_id: order.id,
               kind: :accrual_reversal,
               cycle: accrual.cycle,
               amount: -taken
             }) do
          {:ok, entry} -> entry
          {:error, reason} -> Repo.rollback(reason)
        end
      end
    end)
  end

  def adjust(staff, %Branch{} = branch, client_id, amount, reason)
      when is_integer(amount) and amount != 0 do
    with :ok <- Identity.authorize(staff, "clients.update", branch.id),
         true <- String.trim(reason || "") != "" || {:error, :reason_required} do
      Repo.transaction(fn ->
        lock_account(client_id)
        applied = if amount < 0, do: -min(-amount, balance(client_id)), else: amount

        attrs = %{
          client_id: client_id,
          branch_id: branch.id,
          staff_id: staff.id,
          kind: :adjust,
          amount: applied,
          reason: String.trim(reason),
          remaining: max(applied, 0),
          expires_at: expiry(branch, applied)
        }

        case insert_entry(attrs) do
          {:ok, entry} -> entry
          {:error, error} -> Repo.rollback(error)
        end
      end)
      |> Audit.track(staff, "loyalty.adjusted")
    end
  end

  def adjust(_staff, _branch, _client_id, _amount, _reason), do: {:error, :invalid_amount}

  @doc "Internal positive grant, always called after a unique marketing issue is reserved."
  def grant_system(branch_id, client_id, amount, expires_at, reason)
      when is_integer(amount) and amount > 0 and is_binary(reason) do
    if enabled?(branch_id) do
      insert_entry(%{
        client_id: client_id,
        branch_id: branch_id,
        kind: :adjust,
        amount: amount,
        remaining: amount,
        expires_at: expires_at,
        reason: reason
      })
    else
      {:error, :points_unavailable}
    end
  end

  def expire_due(now \\ DateTime.utc_now(), limit \\ expire_batch_limit()) do
    if not (is_integer(limit) and limit > 0), do: raise(ArgumentError, "limit must be positive")

    due =
      Repo.all(
        from(e in Entry,
          where:
            e.kind in [:accrual, :adjust, :refund] and e.remaining > 0 and e.expires_at <= ^now,
          order_by: [asc: e.expires_at, asc: e.id],
          limit: ^limit
        )
      )

    Enum.reduce(due, 0, fn entry, total ->
      case expire(entry) do
        {:ok, amount} -> total + amount
        _error -> total
      end
    end)
  end

  def expire_batch_limit do
    case Application.get_env(:delivest, :loyalty_expire_batch_limit, 100) do
      limit when is_integer(limit) and limit > 0 -> limit
      _ -> raise ArgumentError, "loyalty_expire_batch_limit must be a positive integer"
    end
  end

  def due_entries?(now \\ DateTime.utc_now()) do
    Repo.exists?(
      from(e in Entry,
        where: e.kind in [:accrual, :adjust, :refund] and e.remaining > 0 and e.expires_at <= ^now
      )
    )
  end

  def summary(branch_id) do
    rows =
      Repo.all(
        from(e in Entry,
          where: e.branch_id == ^branch_id,
          group_by: e.kind,
          select: {e.kind, sum(e.amount)}
        )
      )
      |> Map.new()

    issued = Map.get(rows, :accrual, 0) + positive(Map.get(rows, :adjust, 0))

    %{
      issued: issued,
      reversed: -Map.get(rows, :accrual_reversal, 0),
      expired: -Map.get(rows, :expire, 0),
      liability: Enum.sum(Map.values(rows))
    }
  end

  defp positive(value), do: max(value, 0)

  defp consume(client_id, stars) do
    entries =
      Repo.all(
        from(e in Entry,
          where: e.client_id == ^client_id and e.remaining > 0,
          order_by: [asc_nulls_last: e.expires_at, asc: e.inserted_at]
        )
      )

    Enum.reduce_while(entries, stars, fn
      _entry, 0 ->
        {:halt, 0}

      entry, left ->
        taken = min(entry.remaining, left)
        Repo.update_all(from(e in Entry, where: e.id == ^entry.id), inc: [remaining: -taken])
        {:cont, left - taken}
    end)
  end

  defp expire(entry) do
    Repo.transaction(fn ->
      lock_account(entry.client_id)
      entry = Repo.get!(Entry, entry.id)
      taken = min(entry.remaining, balance(entry.client_id))

      Repo.update_all(from(e in Entry, where: e.id == ^entry.id), set: [remaining: 0])

      if taken > 0 do
        case insert_entry(%{
               client_id: entry.client_id,
               branch_id: entry.branch_id,
               order_id: nil,
               kind: :expire,
               amount: -taken
             }) do
          {:ok, _expired} -> taken
          {:error, reason} -> Repo.rollback(reason)
        end
      else
        0
      end
    end)
  end

  defp expiry(_branch, amount) when amount <= 0, do: nil

  defp expiry(branch, _amount),
    do: DateTime.add(DateTime.utc_now(:second), settings(branch).expire_days, :day)

  defp entry_exists?(order_id, kind),
    do: Repo.exists?(from(e in Entry, where: e.order_id == ^order_id and e.kind == ^kind))

  defp find_entry(order_id, kind),
    do: Repo.one(from(e in Entry, where: e.order_id == ^order_id and e.kind == ^kind))

  defp latest_accrual(order_id),
    do:
      Repo.one(
        from(e in Entry,
          where: e.order_id == ^order_id and e.kind == :accrual,
          order_by: [desc: e.cycle],
          limit: 1
        )
      )

  defp reversal_exists?(order_id, cycle),
    do:
      Repo.exists?(
        from(e in Entry,
          where: e.order_id == ^order_id and e.kind == :accrual_reversal and e.cycle == ^cycle
        )
      )

  defp lock_order(order_id) do
    Ecto.Adapters.SQL.query!(
      Repo,
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      ["loyalty_order:#{order_id}"]
    )
  end

  defp lock_account(client_id) do
    Repo.insert_all(
      Account,
      [%{client_id: client_id, balance: 0, inserted_at: now(), updated_at: now()}],
      on_conflict: :nothing
    )

    Repo.one(from(a in Account, where: a.client_id == ^client_id, lock: "FOR UPDATE"))
  end

  defp insert_entry(attrs) do
    Repo.transaction(fn ->
      lock_account(attrs.client_id)

      entry =
        case Repo.insert(struct(Entry, attrs)) do
          {:ok, entry} -> entry
          {:error, reason} -> Repo.rollback(reason)
        end

      Repo.update_all(from(a in Account, where: a.client_id == ^attrs.client_id),
        inc: [balance: attrs.amount],
        set: [updated_at: now()]
      )

      entry
    end)
  end

  defp now, do: DateTime.utc_now(:second)
end
