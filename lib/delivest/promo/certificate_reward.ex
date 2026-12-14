defmodule Delivest.Promo.CertificateReward do
  @moduledoc "Frontpad rewards are derived from a signed certificate, never from editable prices."

  alias Delivest.Integrations.{Crm, Frontpad, StaffAccess}
  alias Delivest.Integrations.Crm.{BranchSettings, Throttle}
  alias Delivest.Net
  alias Delivest.Net.ProductCrmIds
  import Ecto.Query
  alias Delivest.Promo.{Catalog, Codes, Dsl, Promotion}
  alias Delivest.Repo

  def effect(%{"type" => "percent", "sale" => sale}, _) when sale in 1..100,
    do: {:ok, {:percent, sale, :cart, nil}}

  def effect(%{"type" => "amount", "amount" => amount}, _) when is_integer(amount) and amount > 0,
    do: {:ok, {:amount, amount, :cart}}

  def effect(%{"type" => "product", "product_id" => article, "price" => price}, branch_id)
      when is_integer(price) and price >= 0 do
    with id when is_binary(id) <- ProductCrmIds.by_external_id(branch_id, :frontpad)[article],
         %{^id => %{slug: slug}} when is_binary(slug) <-
           Net.list_branch_products_by_ids(branch_id, [id]) do
      {:ok, if(price == 0, do: {:gift, slug, 1}, else: {:price, slug, price})}
    else
      _ -> {:error, :product_not_found}
    end
  end

  def effect(_, _), do: {:error, :invalid_certificate_response}

  def validate(changeset) do
    import Ecto.Changeset

    case get_field(changeset, :crm_certificate) do
      %{"reward" => true} = certificate ->
        with :public_code <- get_field(changeset, :kind),
             {:ok, expected} <- effect(certificate, get_field(changeset, :branch_id)),
             {:ok, %{effects: [^expected]}} <- Dsl.parse(get_field(changeset, :rules)) do
          put_change(changeset, :combinable, false)
        else
          _ -> add_error(changeset, :rules, "Награда не совпадает с сертификатом Frontpad")
        end

      _ ->
        changeset
    end
  end

  def prepare(cart, proof) do
    promotion = promotion_for(cart.branch_id, cart.promo_code)

    case {promotion, proof} do
      {%Promotion{crm_certificate: %{"provider" => "frontpad"}, enabled: false}, _} ->
        {:error, :promo_certificate_invalid}

      {%Promotion{crm_certificate: %{"reward" => true}} = promo, nil} ->
        {:error, {:check, promo}}

      {%Promotion{id: id, crm_certificate: snapshot}, {id, snapshot, settings}} ->
        case settings_for(cart.branch_id) do
          {:ok, ^settings} -> {:ok, :verified}
          _ -> {:error, :promo_certificate_changed}
        end

      {_, nil} ->
        {:ok, :none}

      _ ->
        {:error, :promo_certificate_changed}
    end
  end

  defp promotion_for(branch_id, code) do
    with %{promotion_id: id} <- Codes.find(branch_id, code) do
      Repo.one(from p in Promotion, where: p.id == ^id, lock: "FOR SHARE")
    end
  end

  def check_promotion(promo) do
    case check(promo.crm_certificate, promo.branch_id) do
      {:ok, settings} ->
        {:ok, {promo.id, promo.crm_certificate, settings}}

      {:error, :promo_certificate_invalid} = error ->
        suspend(promo.id, promo.branch_id, promo.crm_certificate)
        error

      error ->
        error
    end
  end

  def suspend(id, branch_id, snapshot) do
    query =
      from p in Promotion,
        where:
          p.id == ^id and p.branch_id == ^branch_id and
            p.enabled and p.crm_certificate == ^snapshot

    case Repo.update_all(query, set: [enabled: false, updated_at: DateTime.utc_now(:second)]) do
      {1, _} -> Catalog.invalidate_after_commit(branch_id)
      _ -> :ok
    end
  end

  def verify_order(order, proof) do
    case {Enum.find_value(order.promotions, &reward/1), proof} do
      {nil, nil} ->
        {:ok, :none}

      {snapshot, {_, snapshot, settings}} when is_map(snapshot) ->
        verify_export(order, settings, snapshot)

      _ ->
        {:error, :promo_certificate_incompatible}
    end
  end

  defp verify_export(order, settings, snapshot) do
    ids = Enum.map(order.items, & &1.product_id)

    products =
      ProductCrmIds.by_product(ids, :frontpad, order.branch_id)
      |> Map.new(fn {id, external} -> {id, %{external_id: external}} end)

    case Frontpad.OrderPayload.build(order, settings, products) do
      {:ok, %{certificate_snapshot: ^snapshot}} -> {:ok, :verified}
      _ -> {:error, :promo_certificate_incompatible}
    end
  end

  def verify_cart(view) do
    case cart_reward(view) do
      nil ->
        :ok

      snapshot ->
        with %Promotion{enabled: true, crm_certificate: ^snapshot} = promo <-
               promotion_for(view.branch_id, view.code.code),
             {:ok, _proof} <- check_promotion(promo) do
          :ok
        else
          {:error, _} = error -> error
          _ -> {:error, :promo_certificate_invalid}
        end
    end
  end

  # A code can be accepted before its local conditions are met.
  defp cart_reward(%{code: %{status: :pending, code: code}, branch_id: branch_id}) do
    with %{promotion_id: id} <- Delivest.Promo.Codes.find(branch_id, code),
         %{promotion: promotion} <- Delivest.Promo.Catalog.find(branch_id, id) do
      reward(promotion)
    end
  end

  defp cart_reward(view), do: Enum.find_value(view.promotions, &reward/1)

  def reward(%{crm_certificate: %{"provider" => "frontpad", "reward" => true} = snapshot}),
    do: snapshot

  def reward(_), do: nil

  defp settings_for(branch_id) do
    with true <- StaffAccess.allowed?(:frontpad),
         %BranchSettings{frontpad: settings} = crm <- Crm.get_branch_settings(branch_id),
         :frontpad <- BranchSettings.provider_for(crm, :app),
         true <- Frontpad.configured?(settings) do
      {:ok, settings}
    else
      _ -> {:error, :promo_certificate_unavailable}
    end
  end

  defp check(snapshot, branch_id) do
    with {:ok, settings} <- settings_for(branch_id),
         {:ok, current} <-
           Throttle.run_wait(Frontpad.rate_limit(settings), 2_500, fn ->
             Frontpad.get_certificate(settings, snapshot["code"])
           end) do
      if Frontpad.CertificateExport.current?(%{certificate_snapshot: snapshot}, current),
        do: {:ok, settings},
        else: {:error, :promo_certificate_changed}
    else
      {:error, {:throttled, _}} = error -> error
      {:error, {:frontpad, "requests_limit"}} -> {:error, {:throttled, 60_000}}
      {:error, {:frontpad, "invalid_certificate"}} -> {:error, :promo_certificate_invalid}
      _ -> {:error, :promo_certificate_unavailable}
    end
  end
end
