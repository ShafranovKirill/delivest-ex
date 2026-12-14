defmodule Delivest.Promo.CertificateReward do
  @moduledoc "Frontpad rewards are derived from a signed certificate, never from editable prices."

  alias Delivest.Integrations.{Crm, Frontpad, StaffAccess}
  alias Delivest.Integrations.Crm.{BranchSettings, Throttle}
  alias Delivest.Net
  alias Delivest.Net.ProductCrmIds
  alias Delivest.Promo.Dsl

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

  def verify_order(order) do
    case Enum.find_value(order.promotions, &reward/1) do
      nil ->
        {:ok, :none}

      snapshot ->
        with {:ok, settings} <- check(snapshot, order.branch_id) do
          verify_export(order, settings, snapshot)
        end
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
        with {:ok, _settings} <- check(snapshot, view.branch_id), do: :ok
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

  defp check(snapshot, branch_id) do
    with true <- StaffAccess.allowed?(:frontpad),
         %BranchSettings{frontpad: settings} = crm <- Crm.get_branch_settings(branch_id),
         :frontpad <- BranchSettings.provider_for(crm, :app),
         true <- Frontpad.configured?(settings),
         {:ok, current} <-
           Throttle.run(Frontpad.rate_limit(settings), fn ->
             Frontpad.get_certificate(settings, snapshot["code"])
           end) do
      if Frontpad.CertificateExport.current?(%{certificate_snapshot: snapshot}, current),
        do: {:ok, settings},
        else: {:error, :promo_certificate_changed}
    else
      {:error, {:frontpad, "invalid_certificate"}} -> {:error, :promo_certificate_invalid}
      _ -> {:error, :promo_certificate_unavailable}
    end
  end
end
