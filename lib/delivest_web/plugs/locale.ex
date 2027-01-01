defmodule DelivestWeb.Plugs.Locale do
  @behaviour Plug
  import Plug.Conn

  def default_locale do
    Delivest.Locale.default()
  end

  def supported_locales, do: Delivest.Locale.supported()

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    locale = get_session(conn, :locale) || default_locale()
    set_locale(locale)
    conn
  end

  def restore_from_session(session) do
    locale = Map.get(session, "locale", default_locale())
    set_locale(locale)
    locale
  end

  def set_locale(locale) when locale in ["en", "ru"] do
    Gettext.put_locale(DelivestWeb.Gettext, locale)
    Gettext.put_locale(Delivest.Gettext, locale)
  end

  def set_locale(_), do: set_locale(default_locale())
end
