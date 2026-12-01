defmodule DelivestWeb.Client.MobileLinksController do
  use DelivestWeb, :controller

  def asset_links(conn, _params) do
    conn
    |> put_resp_header("cache-control", "public, max-age=300")
    |> json(Delivest.Mobile.Registry.asset_links(conn.host))
  end

  def campaign(conn, %{"id" => id}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         branch when is_binary(branch) <- Delivest.Mobile.Campaigns.landing_branch(id) do
      url = String.trim_trailing(Delivest.PublicSite.primary_url(), "/")

      conn
      |> put_resp_header("referrer-policy", "no-referrer")
      |> redirect(
        external:
          url <> "/" <> URI.encode(branch, &URI.char_unreserved?/1) <> "?mobile_campaign=" <> id
      )
    else
      _ -> send_resp(conn, :not_found, "")
    end
  end

  def order(conn, %{"branch" => branch, "id" => id}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <- Regex.match?(~r/\A[a-z0-9][a-z0-9_-]{0,99}\z/i, branch) do
      url = String.trim_trailing(Delivest.PublicSite.primary_url(), "/")
      redirect(conn, external: url <> "/" <> branch <> "?order=" <> id)
    else
      _ -> send_resp(conn, :not_found, "")
    end
  end
end
