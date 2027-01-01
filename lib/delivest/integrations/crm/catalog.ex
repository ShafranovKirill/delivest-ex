defmodule Delivest.Integrations.Crm.Catalog do
  import Ecto.Query, only: [from: 2]

  alias Delivest.Identity
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.{Availability, Crm}
  alias Delivest.Integrations.Crm.Catalog.Provider
  alias Delivest.Integrations.Crm.{BranchSettings, CatalogCheck, CatalogSnapshot}
  alias Delivest.Integrations.Journal
  alias Delivest.{Net, Repo}
  alias Delivest.Net.ProductCrmIds

  @refresh_interval_s 3600

  def get_snapshot(branch_id, provider) do
    Repo.get_by(CatalogSnapshot, branch_id: branch_id, provider: to_string(provider))
  end

  def refresh_available_at(nil), do: nil

  def refresh_available_at(%CatalogSnapshot{checked_at: checked_at}),
    do: DateTime.add(checked_at, @refresh_interval_s)

  @doc "Trusted scheduled refresh. Staff callers must use refresh/3."
  def refresh(branch_id, provider), do: refresh_manual(nil, branch_id, provider)

  defp refresh_manual(staff, branch_id, provider) do
    snapshot = Repo.get_by(CatalogSnapshot, branch_id: branch_id)

    with :ok <- ensure_refresh_available(snapshot, to_string(provider)),
         {:ok, module, context} <- refresh_source(branch_id, provider),
         {:ok, catalog} <-
           Journal.scope([branch_id: branch_id], fn ->
             Provider.fetch(module, context.settings)
           end) do
      publish(branch_id, provider, catalog, Map.merge(context, %{staff: staff, mode: :manual}))
    end
  end

  def refresh(branch_id, provider, generation) when is_integer(generation) do
    snapshot = Repo.get_by(CatalogSnapshot, branch_id: branch_id)

    with true <- Availability.crm_allowed?(branch_id, provider, :catalog, generation),
         :ok <- ensure_refresh_available(snapshot, to_string(provider)),
         {:ok, module, context} <- refresh_source(branch_id, provider),
         true <- context.generation == generation,
         true <- Availability.crm_allowed?(branch_id, provider, :catalog, generation),
         {:ok, catalog} <-
           Journal.scope([branch_id: branch_id], fn ->
             Provider.fetch(module, context.settings)
           end),
         true <- Availability.crm_allowed?(branch_id, provider, :catalog, generation) do
      publish(branch_id, provider, catalog, Map.merge(context, %{staff: nil, mode: :scheduled}))
    else
      false -> {:error, :disabled}
      other -> other
    end
  end

  def refresh(staff, branch_id, provider) do
    with :ok <- Identity.authorize_fresh(staff, "integrations.update", branch_id),
         do: refresh_manual(staff, branch_id, provider)
  end

  @doc "Fetches the current provider catalog without changing the saved snapshot."
  def fetch_current(branch_id, provider) do
    with {:ok, module, settings} <- source(branch_id, provider) do
      Journal.scope([branch_id: branch_id], fn -> Provider.fetch(module, settings) end)
    end
  end

  def issues(_branch_id, nil), do: []

  def issues(branch_id, %CatalogSnapshot{provider: provider, products: crm_products}) do
    branch_id
    |> Net.list_branch_products()
    |> with_crm_ids(provider, branch_id)
    |> CatalogCheck.issues(crm_products)
  end

  defp with_crm_ids(products, provider, branch_id) do
    crm_ids = products |> Enum.map(& &1.id) |> ProductCrmIds.by_product(provider, branch_id)

    Enum.map(
      products,
      &%{id: &1.id, name: &1.name, price: &1.price, external_id: crm_ids[&1.id]}
    )
  end

  defp ensure_refresh_available(%CatalogSnapshot{provider: provider} = snapshot, provider) do
    available_at = refresh_available_at(snapshot)

    if DateTime.compare(DateTime.utc_now(), available_at) == :lt,
      do: {:error, {:too_early, available_at}},
      else: :ok
  end

  defp ensure_refresh_available(_snapshot, _name), do: :ok

  defp source(branch_id, provider) do
    with {:ok, name, module} <- Crm.provider_module(provider),
         %BranchSettings{} = crm <- Crm.get_branch_settings(branch_id),
         %{} = settings <- Map.get(crm, name) do
      {:ok, module, settings}
    else
      {:error, :unknown_provider} -> {:error, :unknown_provider}
      _ -> {:error, :missing_settings}
    end
  end

  defp refresh_source(branch_id, provider) do
    with {:ok, name, module} <- Crm.provider_module(provider),
         %BranchSettings{} = crm <- Crm.get_branch_settings(branch_id),
         %{} = settings <- Map.get(crm, name) do
      {:ok, module, %{settings: settings, generation: crm.generation, selected: crm.provider}}
    else
      {:error, :unknown_provider} -> {:error, :unknown_provider}
      _ -> {:error, :missing_settings}
    end
  end

  defp publish(branch_id, provider, catalog, context) do
    Repo.transaction(fn ->
      Repo.one(from(i in BranchInfo, where: i.branch_id == ^branch_id, lock: "FOR NO KEY UPDATE"))

      with :ok <- authorize_staff(context.staff, branch_id),
           :ok <- source_unchanged(branch_id, provider, context),
           :ok <- allowed_mode(context.mode, branch_id, provider, context.generation),
           snapshot = Repo.get_by(CatalogSnapshot, branch_id: branch_id),
           :ok <- ensure_refresh_available(snapshot, to_string(provider)) do
        save(snapshot, branch_id, provider, catalog)
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:settings_changed)
      end
    end)
  end

  defp source_unchanged(branch_id, provider, context) do
    case refresh_source(branch_id, provider) do
      {:ok, _module, current} ->
        if current == Map.take(context, [:settings, :generation, :selected]),
          do: :ok,
          else: {:error, :settings_changed}

      _ ->
        {:error, :settings_changed}
    end
  end

  defp authorize_staff(nil, _branch_id), do: :ok

  defp authorize_staff(staff, branch_id),
    do: Identity.authorize_fresh(staff, "integrations.update", branch_id)

  defp allowed_mode(:manual, _branch_id, _provider, _generation), do: :ok

  defp allowed_mode(:scheduled, branch_id, provider, generation) do
    if Availability.crm_allowed?(branch_id, provider, :catalog, generation),
      do: :ok,
      else: {:error, :disabled}
  end

  defp save(snapshot, branch_id, provider, catalog) do
    Repo.insert_or_update!(
      Ecto.Changeset.change(snapshot || %CatalogSnapshot{branch_id: branch_id}, %{
        provider: to_string(provider),
        products: Enum.map(catalog, &Map.new(&1, fn {key, value} -> {to_string(key), value} end)),
        checked_at: DateTime.utc_now(:second)
      })
    )
  end
end
