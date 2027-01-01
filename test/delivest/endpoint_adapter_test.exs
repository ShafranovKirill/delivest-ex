defmodule Delivest.EndpointAdapterTest do
  use ExUnit.Case, async: true

  alias Delivest.EndpointAdapter

  test "mobile tokens remain compatible with Endpoint signatures" do
    salt = "android client access v1"
    value = Ecto.UUID.generate()

    old_token = Phoenix.Token.sign(DelivestWeb.Endpoint, salt, value)
    assert {:ok, ^value} = EndpointAdapter.verify(salt, old_token, max_age: 900)

    new_token = EndpointAdapter.sign(salt, value)
    assert {:ok, ^value} = Phoenix.Token.verify(DelivestWeb.Endpoint, salt, new_token)
  end

  test "web locale also selects the domain translation backend" do
    for locale <- ["ru", "en"] do
      DelivestWeb.Plugs.Locale.set_locale(locale)
      assert Gettext.get_locale(DelivestWeb.Gettext) == locale
      assert Gettext.get_locale(Delivest.Gettext) == locale
    end

    assert DelivestWeb.Plugs.Locale.restore_from_session(%{"locale" => "ru"}) == "ru"
    assert Gettext.get_locale(Delivest.Gettext) == "ru"
  end
end
