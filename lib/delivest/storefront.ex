defmodule Delivest.Storefront do
  @moduledoc "Public, explicitly serialized startup data for the client storefront."
  import Ecto.Query

  alias Delivest.{Franchise, Identity, Repo}
  alias Delivest.Integrations.{Dadata, Zvonok}
  alias Delivest.Franchise.Rating
  alias Delivest.Franchise.SettingsStore
  alias Delivest.Storefront.PublicOffers
  alias Delivest.Promo.Promotion

  alias Delivest.Storefront.{
    AdvertisingProjection,
    BranchProjection,
    FranchiseProjection,
    MenuProjection,
    Revisions,
    StoriesProjection
  }

  @cache :storefront_cache
  @cache_max_ms :timer.hours(1)

  defdelegate get_menu_for_branch(branch_id), to: Delivest.Storefront.Menu
  defdelegate menu(branch_id), to: PublicOffers
  defdelegate product(branch_id, key), to: PublicOffers
  defdelegate category_preview(branch_id, category_id), to: PublicOffers
  defdelegate batches(branch_id), to: PublicOffers

  @doc "Transaction scoped availability check for public checkout."
  defdelegate ensure_checkout_available(repo, branch_id),
    to: Delivest.Storefront.Maintenance,
    as: :ensure_available

  def bootstrap(params), do: retry_stale(fn -> do_bootstrap(params) end, 2)

  @sections ~w(franchise branches menu stories advertising)

  def section(name, params) when name in @sections do
    retry_stale(fn -> do_section(name, params) end, 2)
  end

  def section(_name, _params), do: {:error, :unknown_section}

  defp do_section(name, params) do
    locale = MenuProjection.normalize_locale(params["locale"])
    branch_id = normalize_id(params["branch_id"])

    cond do
      name in ~w(menu stories advertising) and is_nil(branch_id) ->
        {:error, :invalid_branch}

      Map.has_key?(params, "branch_id") and is_nil(branch_id) ->
        {:error, :invalid_branch}

      true ->
        load_section(name, branch_id, locale)
    end
  end

  defp load_section("franchise", _branch_id, _locale) do
    with {:ok, revision} <- Revisions.current("franchise"),
         {:ok, {:timed, data, boundary}} <- cached({:franchise, revision}, &load_franchise/0),
         :fresh <- if(crossed_boundary?(boundary), do: :stale, else: :fresh),
         true <- Revisions.current("franchise") == {:ok, revision} do
      {:ok, %{data: data, revision: revision, valid_until: valid_until([boundary])}}
    else
      :stale -> {:error, :stale}
      false -> {:error, :stale}
      error -> error
    end
  end

  defp load_section("branches", _branch_id, _locale) do
    with {:ok, revision} <- Revisions.current("branches"),
         {:ok, {:timed, branches, boundary}} <- cached({:branches, revision}, &load_branches/0),
         :fresh <- if(crossed_boundary?(boundary), do: :stale, else: :fresh),
         true <- Revisions.current("branches") == {:ok, revision} do
      {:ok,
       %{
         data: Enum.map(branches.full, &Map.fetch!(branches.details, &1.id)),
         revision: revision,
         valid_until: valid_until([boundary])
       }}
    else
      :stale -> {:error, :stale}
      false -> {:error, :stale}
      error -> error
    end
  end

  defp load_section(name, branch_id, locale) do
    with {:ok, branches_revision} <- Revisions.current("branches"),
         {:ok, {:timed, branches, branch_boundary}} <-
           cached({:branches, branches_revision}, &load_branches/0),
         :active <-
           if(Enum.any?(branches.full, &(&1.id == branch_id)), do: :active, else: :missing),
         {:ok, revision} <- section_revision(name, branch_id, branches_revision),
         {:ok, data, boundary} <- section_data(name, branch_id, locale, revision),
         :fresh <-
           if(crossed_boundary?(branch_boundary) or crossed_boundary?(boundary),
             do: :stale,
             else: :fresh
           ),
         true <- Revisions.current("branches") == {:ok, branches_revision},
         true <- section_revision(name, branch_id, branches_revision) == {:ok, revision} do
      {:ok,
       %{
         data: data,
         revision: revision,
         valid_until: valid_until([branch_boundary, boundary])
       }}
    else
      :missing -> {:error, :not_found}
      :stale -> {:error, :stale}
      false -> {:error, :stale}
      {:error, :not_found} = error -> error
      error -> error
    end
  end

  defp section_data("menu", branch_id, locale, revision),
    do: maybe_menu(branch_id, locale, revision)

  defp section_data("stories", branch_id, _locale, revision) do
    with {:ok, data} <- maybe_stories(branch_id, revision), do: {:ok, data, nil}
  end

  defp section_data("advertising", branch_id, _locale, revision) do
    with {:ok, data} <- maybe_advertising(branch_id, revision), do: {:ok, data, nil}
  end

  defp do_bootstrap(params) do
    slug = normalize_slug(params["slug"])
    locale = MenuProjection.normalize_locale(params["locale"])
    preferred_id = normalize_id(params["branch_id"])

    with {:ok, branches_revision} <- Revisions.current("branches"),
         {:ok, {:timed, branches, branch_boundary}} <-
           cached({:branches, branches_revision}, &load_branches/0) do
      preferred = if preferred_id, do: Enum.find(branches.full, &(&1.id == preferred_id))

      selected =
        cond do
          slug -> Enum.find(branches.full, &(&1.slug == slug))
          preferred -> preferred
          length(branches.full) == 1 -> hd(branches.full)
          true -> nil
        end

      if Map.has_key?(params, "slug") && is_nil(selected) do
        {:error, :not_found}
      else
        assemble(branches, branches_revision, selected, locale, branch_boundary)
      end
    end
  end

  def manifest(branch_id), do: retry_stale(fn -> do_manifest(branch_id) end, 2)

  defp do_manifest(branch_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(branch_id),
         {:ok, branches_revision} <- Revisions.current("branches"),
         {:ok, {:timed, branches, branch_boundary}} <-
           cached({:branches, branches_revision}, &load_branches/0),
         true <- Enum.any?(branches.full, &(&1.id == uuid)),
         {:ok, revisions} <- section_revisions(uuid, branches_revision),
         {:ok, advertising} <-
           cached({:advertising, uuid, revisions.advertising}, fn ->
             AdvertisingProjection.for_branch(uuid)
           end) do
      result = %{
        revisions: revisions,
        advertising: advertising,
        valid_until: valid_until([branch_boundary])
      }

      if revisions_current?(uuid, revisions), do: {:ok, result}, else: {:error, :stale}
    else
      false -> {:error, :not_found}
      :error -> {:error, :not_found}
      error -> error
    end
  end

  defp retry_stale(fun, attempts) do
    case fun.() do
      {:error, :stale} when attempts > 1 ->
        Revisions.sync()
        retry_stale(fun, attempts - 1)

      result ->
        result
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def watermark(branch_id) do
    with {:ok, manifest} <- manifest(branch_id) do
      {:ok, Map.take(manifest, [:revisions, :valid_until])}
    end
  end

  defp assemble(branches, branches_revision, selected, locale, branch_boundary) do
    branch_id = selected && selected.id

    with {:ok, franchise_revision} <- Revisions.current("franchise"),
         {:ok, {:timed, franchise, franchise_boundary}} <-
           cached({:franchise, franchise_revision}, &load_franchise/0),
         {:ok, revisions} <- section_revisions(branch_id, branches_revision, franchise_revision),
         {:ok, menu, menu_boundary} <- maybe_menu(branch_id, locale, revisions.menu),
         {:ok, stories} <- maybe_stories(branch_id, revisions.stories),
         {:ok, advertising} <- maybe_advertising(branch_id, revisions.advertising) do
      result = %{
        schema_version: 1,
        locale: locale,
        revisions: revisions,
        valid_until: valid_until([franchise_boundary, branch_boundary, menu_boundary]),
        franchise: franchise,
        branches: branches.compact,
        selected_branch: if(selected, do: branches.details[branch_id]),
        menu: menu,
        stories: stories,
        advertising: advertising
      }

      if revisions_current?(branch_id, revisions), do: {:ok, result}, else: {:error, :stale}
    end
  end

  defp maybe_menu(nil, _locale, _revision), do: {:ok, nil, nil}

  defp maybe_menu(branch_id, locale, revision) do
    case cached({:menu, branch_id, locale, revision}, fn ->
           stops = PublicOffers.stop_snapshot(branch_id)
           boundary = next_menu_boundary(branch_id, stops.boundary)

           case load_menu(branch_id, locale, stops) do
             {:error, _} = error ->
               error

             data ->
               if crossed_boundary?(boundary),
                 do: {:error, :stale},
                 else: {:timed, data, boundary}
           end
         end) do
      {:ok, {:timed, data, boundary}} -> {:ok, data, boundary}
      error -> error
    end
  end

  defp maybe_stories(nil, _revision), do: {:ok, nil}

  defp maybe_stories(branch_id, revision),
    do: cached({:stories, branch_id, revision}, fn -> load_stories(branch_id) end)

  defp maybe_advertising(nil, _revision), do: {:ok, nil}

  defp maybe_advertising(branch_id, revision),
    do:
      cached({:advertising, branch_id, revision}, fn ->
        AdvertisingProjection.for_branch(branch_id)
      end)

  defp section_revisions(branch_id, branches_revision \\ nil, franchise_revision \\ nil)

  defp section_revisions(nil, branches_revision, franchise_revision) do
    with {:ok, franchise} <- current_or_value("franchise", franchise_revision) do
      {:ok,
       %{
         franchise: franchise,
         branches: branches_revision,
         menu: nil,
         stories: nil,
         advertising: nil
       }}
    end
  end

  defp section_revisions(branch_id, branches_revision, franchise_revision) do
    with {:ok, franchise} <- current_or_value("franchise", franchise_revision),
         {:ok, branches} <- current_or_value("branches", branches_revision),
         {:ok, menu} <- section_revision("menu", branch_id, branches),
         {:ok, stories} <- stories_revision(branch_id, menu),
         {:ok, advertising} <- Revisions.current("advertising", branch_id) do
      {:ok,
       %{
         franchise: franchise,
         branches: branches,
         menu: menu,
         stories: stories,
         advertising: advertising
       }}
    end
  end

  defp current_or_value(section, nil), do: Revisions.current(section)
  defp current_or_value(_section, value), do: {:ok, value}

  defp section_revision("menu", branch_id, branches) do
    with {:ok, menu} <- Revisions.current("menu", branch_id), do: {:ok, menu <> "|" <> branches}
  end

  defp section_revision("stories", branch_id, branches) do
    with {:ok, menu} <- section_revision("menu", branch_id, branches),
         do: stories_revision(branch_id, menu)
  end

  defp section_revision(name, branch_id, _branches), do: Revisions.current(name, branch_id)

  # Category visibility and CRM routing can change the product link even when
  # no stock or product row changes. Keep section, manifest and bootstrap aligned.
  defp stories_revision(branch_id, menu) do
    with {:ok, stories} <- Revisions.current("stories", branch_id),
         do: {:ok, stories <> "|" <> menu}
  end

  defp revisions_current?(branch_id, expected) do
    current =
      if is_nil(branch_id) do
        with {:ok, branches} <- Revisions.current("branches") do
          section_revisions(nil, branches)
        end
      else
        section_revisions(branch_id)
      end

    case current do
      {:ok, ^expected} -> true
      _ -> false
    end
  end

  defp crossed_boundary?(nil), do: false
  defp crossed_boundary?(boundary), do: DateTime.compare(DateTime.utc_now(), boundary) != :lt

  defp cached(key, loader) do
    result =
      try do
        Cachex.fetch(@cache, key, fn _ ->
          case loader.() do
            {:error, _} = error ->
              {:ignore, error}

            {:timed, _data, boundary} = timed ->
              if fresh_key?(key) and not crossed_boundary?(boundary),
                do: {:commit, timed, expire: ttl_until(boundary)},
                else: {:ignore, {:error, :stale}}

            data ->
              if fresh_key?(key),
                do: {:commit, data, expire: @cache_max_ms},
                else: {:ignore, {:error, :stale}}
          end
        end)
      rescue
        _ -> {:error, :unavailable}
      catch
        :exit, _ -> {:error, :unavailable}
      end

    case result do
      {:ok, {:error, _} = error} -> error
      {:ignore, {:error, _} = error} -> error
      {:ok, value} -> {:ok, value}
      {:commit, value} -> {:ok, value}
      _ -> {:error, :unavailable}
    end
  end

  defp fresh_key?({:franchise, revision}), do: Revisions.db_matches?("franchise", "*", revision)
  defp fresh_key?({:branches, revision}), do: Revisions.db_matches?("branches", "*", revision)

  defp fresh_key?({:menu, branch_id, _locale, revision}) do
    case String.split(revision, "|") do
      [menu, branches] ->
        Revisions.db_matches?([{"menu", branch_id, menu}, {"branches", "*", branches}])

      _ ->
        false
    end
  end

  defp fresh_key?({:stories, branch_id, revision}) do
    case String.split(revision, "|") do
      [stories, menu, branches] ->
        Revisions.db_matches?([
          {"stories", branch_id, stories},
          {"menu", branch_id, menu},
          {"branches", "*", branches}
        ])

      _ ->
        false
    end
  end

  defp fresh_key?({:advertising, branch_id, revision}),
    do: Revisions.db_matches?("advertising", branch_id, revision)

  defp ttl_until(nil), do: @cache_max_ms

  defp ttl_until(boundary) do
    max(1, min(@cache_max_ms, DateTime.diff(boundary, DateTime.utc_now(), :millisecond)))
  end

  defp valid_until(boundaries) do
    now = DateTime.utc_now()
    lease = DateTime.add(now, Revisions.lease_remaining_ms(), :millisecond)

    boundaries
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(lease, fn boundary, earliest ->
      if DateTime.compare(boundary, earliest) == :lt, do: boundary, else: earliest
    end)
    |> DateTime.to_iso8601()
  end

  defp load_franchise do
    settings = SettingsStore.get_uncached()
    now = DateTime.utc_now()
    rating = Rating.current(:yandex)

    rating =
      if rating && DateTime.compare(now, DateTime.add(rating.fetched_at, 7, :day)) == :lt,
        do: rating,
        else: nil

    boundary = if rating, do: DateTime.add(rating.fetched_at, 7, :day), else: nil

    data =
      FranchiseProjection.show(%{
        settings: settings,
        documents: Franchise.list_documents(),
        address_map: Dadata.active?(),
        client_auth: Identity.client_auth_enabled?(),
        client_auth_required: settings.client_auth_required,
        login_call_mode: Zvonok.login_call_mode(),
        rating:
          if(rating,
            do: %{value: rating.rating, count: rating.reviews_count, url: nil},
            else: nil
          )
      })

    {:timed, data, boundary}
  end

  defp load_branches do
    full = Identity.list_branches(preload: [:info])

    started_at = DateTime.utc_now()

    boundary =
      full
      |> Enum.flat_map(fn branch ->
        case branch.info do
          %{intake: %{paused_until: paused, load_until: loaded}} -> [paused, loaded]
          _ -> []
        end
      end)
      |> Enum.filter(&(match?(%DateTime{}, &1) and DateTime.compare(&1, started_at) == :gt))
      |> Enum.min_by(&DateTime.to_unix(&1, :millisecond), fn -> nil end)

    details =
      full
      |> BranchProjection.prepare()
      |> BranchProjection.index()
      |> Map.new(&{&1.id, &1})

    compact = Enum.map(full, &BranchProjection.compact(Map.fetch!(details, &1.id)))

    if crossed_boundary?(boundary) do
      {:error, :stale}
    else
      {:timed,
       %{full: Enum.map(full, &Map.take(&1, [:id, :slug])), details: details, compact: compact},
       boundary}
    end
  end

  defp load_menu(branch_id, locale, stops) do
    case PublicOffers.menu_fresh_known_active(branch_id, stops) do
      {:ok, categories} ->
        MenuProjection.localize(categories, locale)

      _ ->
        {:error, :unavailable}
    end
  end

  defp next_menu_boundary(branch_id, stop_boundary) do
    now = DateTime.utc_now()

    promotions =
      Repo.all(
        from(p in Promotion,
          where: p.branch_id == ^branch_id and p.enabled and is_nil(p.deleted_at),
          select: {p.starts_at, p.ends_at}
        )
      )

    menu_boundary(
      stop_boundary,
      Enum.flat_map(promotions, fn {start, finish} -> [start, finish] end),
      now
    )
  end

  @doc false
  def menu_boundary(stop_boundary, promotion_times, now) do
    promotion_boundary =
      promotion_times
      |> Enum.reject(&is_nil/1)
      |> Enum.filter(&(DateTime.compare(&1, now) == :gt))
      |> Enum.min_by(&DateTime.to_unix(&1, :millisecond), fn -> nil end)

    [stop_boundary, promotion_boundary]
    |> Enum.reject(&is_nil/1)
    |> Enum.min_by(&DateTime.to_unix(&1, :millisecond), fn -> nil end)
  end

  defp load_stories(branch_id) do
    branch_id
    |> Delivest.Net.Stocks.list_stocks_uncached_for_branch()
    |> StoriesProjection.list()
  end

  defp normalize_slug(value) when is_binary(value) and byte_size(value) in 1..128,
    do: String.trim(value)

  defp normalize_slug(_), do: nil

  defp normalize_id(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      _ -> nil
    end
  end

  defp normalize_id(_), do: nil
end
