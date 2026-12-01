defmodule Delivest.Mobile.Registry do
  import Ecto.Query

  alias Delivest.Mobile.Application, as: MobileApp
  alias Delivest.{Audit, Identity, PublicSite, Repo}

  @fields ~w(app_id application_id brand environment api_domain links_domain certificate_fingerprints push_project_id rustore_url published_version)a
  @registry_lock 78_410_991

  def trusted_domains do
    endpoint = Application.get_env(:delivest, DelivestWeb.Endpoint, [])[:url] || []
    hosts = Enum.map(PublicSite.origins(), &URI.parse(&1).host)
    [endpoint[:host] | hosts] |> Enum.filter(&is_binary/1) |> Enum.uniq()
  end

  def editing_allowed?(staff), do: Identity.can?(Identity.fresh_staff(staff), "admin")

  def get_registration(environment) when environment in ["test", "production"] do
    Repo.get_by(MobileApp, environment: environment) || %MobileApp{environment: environment}
  end

  def lookup(conn) do
    with [id] <- Plug.Conn.get_req_header(conn, "x-delivest-app-id"),
         {:ok, id} <- Ecto.UUID.cast(id),
         %MobileApp{} = app <- Repo.get_by(MobileApp, app_id: id, active: true),
         true <- app.api_domain == conn.host do
      app
    else
      _ -> nil
    end
  end

  def asset_links(host) do
    Repo.all(from app in MobileApp, where: app.links_domain == ^host and app.active == true)
    |> Enum.map(fn app ->
      %{
        relation: ["delegate_permission/common.handle_all_urls"],
        target: %{
          namespace: "android_app",
          package_name: app.application_id,
          sha256_cert_fingerprints: app.certificate_fingerprints
        }
      }
    end)
  end

  def snapshot do
    registrations = Repo.all(from app in MobileApp, order_by: [asc: app.environment])

    %{
      registry_revision:
        registrations |> Enum.map(& &1.registry_revision) |> Enum.max(fn -> 0 end),
      applications:
        for app <- registrations, app.active do
          app |> Map.take(@fields) |> Map.put(:api_contract_version, 1)
        end
    }
  end

  def change(app, attrs \\ %{}), do: MobileApp.changeset(app, attrs, trusted_domains())

  def save(staff, environment, expected_revision, attrs)
      when environment in ["test", "production"] do
    if editing_allowed?(staff) do
      result =
        Repo.transaction(fn ->
          Repo.query!("SELECT pg_advisory_xact_lock($1)", [@registry_lock])
          app = get_registration(environment)
          if (app.registry_revision || 0) != expected_revision, do: Repo.rollback(:stale)

          changeset = change(app, attrs)
          revision = (Repo.aggregate(MobileApp, :max, :registry_revision) || 0) + 1

          if map_size(changeset.changes) == 0 and changeset.valid? and app.app_id do
            {app, nil}
          else
            fields = changeset.changes |> Map.keys() |> Enum.sort()

            case changeset
                 |> Ecto.Changeset.put_change(:registry_revision, revision)
                 |> Repo.insert_or_update() do
              {:ok, saved} ->
                case Audit.record(
                       staff,
                       "mobile_registration.update",
                       saved,
                       publish: false,
                       metadata: %{registry_revision: revision, fields: fields}
                     ) do
                  {:ok, event} -> {saved, event}
                  {:error, reason} -> Repo.rollback(reason)
                end

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          end
        end)

      case result do
        {:ok, {app, event}} ->
          if event, do: Audit.publish(event)
          {:ok, app}

        error ->
          error
      end
    else
      {:error, :forbidden}
    end
  end
end
