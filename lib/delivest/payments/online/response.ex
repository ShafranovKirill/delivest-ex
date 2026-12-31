defmodule Delivest.Payments.Online.Response do
  @moduledoc false

  @payment_statuses ["pending", "waiting_for_capture", "succeeded", "canceled"]

  def normalize_payment(remote, expected_id \\ nil)

  def normalize_payment(%{"id" => id, "status" => status} = remote, expected_id)
      when is_binary(id) and status in @payment_statuses do
    if is_nil(expected_id) or id == expected_id,
      do: {:ok, remote},
      else: {:error, :payment_id_mismatch}
  end

  def normalize_payment(_remote, _expected_id), do: {:error, :bad_response}

  def confirmation(%{"id" => id, "confirmation" => %{"confirmation_url" => url}})
      when is_binary(id) and is_binary(url),
      do: {:ok, id, url}

  def confirmation(%{"id" => id, "status" => status})
      when is_binary(id) and status in ["waiting_for_capture", "succeeded", "canceled"],
      do: {:ok, id, nil}

  def confirmation(_body), do: :error

  def check_recipient(%{"recipient" => %{"account_id" => id}}, shop_id)
      when is_binary(shop_id),
      do: if(to_string(id) == shop_id, do: :ok, else: {:error, :saved_payment_shop_changed})

  def check_recipient(_remote, _shop_id), do: :ok

  def check_create_recipient(remote, %{"shop_id" => shop_id}, _current_shop_id) do
    case remote["recipient"] do
      %{"account_id" => ^shop_id} -> :ok
      _ -> {:error, :saved_payment_shop_changed}
    end
  end

  def check_create_recipient(remote, _context, shop_id), do: check_recipient(remote, shop_id)

  def verify_shop(settings, payment) do
    shop = payment.details["shop_id"] || payment.details["provider_shop_id"]
    if shop && shop != settings.shop_id, do: {:error, :shop_mismatch}, else: :ok
  end
end
