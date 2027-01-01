defmodule Delivest.Integrations.AssemblyTest do
  use ExUnit.Case, async: true

  alias Delivest.Integrations.Assembly
  alias Delivest.Integrations.Journal.Mask

  test "HTTP journal and masker are supplied by the composition root" do
    assert Application.fetch_env!(:delivest, :http_journal) == Delivest.Integrations.Journal
    assert Application.fetch_env!(:delivest, :http_journal_mask) == Mask

    url = Assembly.public_url() <> "/integrations/yookassa/callback-secret"

    assert Mask.path(url, %{token: "callback-secret"}) ==
             Assembly.public_url() <> "/integrations/yookassa/***"

    assert Application.fetch_env!(:delivest, :integration_endpoint) == DelivestWeb.Endpoint
  end

  test "callback paths retain their existing public addresses" do
    assert Delivest.Integrations.Crm.webhook_url(:frontpad, "token") ==
             Assembly.public_url() <> "/integrations/crm/frontpad/token"

    assert Delivest.Integrations.Yookassa.webhook_url("token") ==
             Assembly.public_url() <> "/integrations/yookassa/token"

    assert Delivest.Integrations.YandexEda.base_url() ==
             Assembly.public_url() <> "/integrations/yandex-eda"
  end
end
