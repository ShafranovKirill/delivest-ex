defmodule Delivest.Mobile.Application do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:app_id, :binary_id, autogenerate: true}
  @fields ~w(application_id brand api_domain links_domain certificate_fingerprints push_project_id rustore_url published_version active)a
  @fingerprint ~r/\A(?:[A-F0-9]{2}:){31}[A-F0-9]{2}\z/

  schema "mobile_applications" do
    field :application_id, :string
    field :brand, :string
    field :environment, :string
    field :api_domain, :string
    field :links_domain, :string
    field :certificate_fingerprints, {:array, :string}, default: []
    field :push_project_id, :string
    field :rustore_url, :string
    field :published_version, :string
    field :active, :boolean, default: true
    field :registry_revision, :integer
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(app, attrs, trusted_domains) do
    app
    |> cast(attrs, @fields)
    |> update_change(:api_domain, &normalize_domain/1)
    |> update_change(:links_domain, &normalize_domain/1)
    |> update_change(:push_project_id, &normalize_project/1)
    |> validate_required(
      ~w(application_id brand environment api_domain links_domain certificate_fingerprints active)a
    )
    |> validate_inclusion(:environment, ~w(test production))
    |> validate_format(:application_id, ~r/\A[a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z][a-zA-Z0-9_]*)+\z/)
    |> validate_length(:application_id, max: 180)
    |> validate_length(:brand, max: 100)
    |> validate_length(:push_project_id, max: 100)
    |> validate_length(:published_version, max: 80)
    |> validate_length(:rustore_url, max: 255)
    |> validate_inclusion(:api_domain, trusted_domains)
    |> validate_inclusion(:links_domain, trusted_domains)
    |> validate_change(:certificate_fingerprints, &validate_fingerprints/2)
    |> validate_change(:rustore_url, &validate_store_url/2)
    |> protect_published_package(app)
    |> unique_constraint(:environment)
    |> unique_constraint(:application_id)
  end

  def normalize_domain(nil), do: nil

  def normalize_domain(value),
    do: value |> String.trim() |> String.downcase() |> String.replace_suffix(".", "")

  def normalize_project(nil), do: nil
  def normalize_project(value), do: value |> String.trim() |> nil_if_empty()

  defp nil_if_empty(""), do: nil
  defp nil_if_empty(value), do: value

  defp validate_fingerprints(field, values) do
    if length(values) in 1..4 and Enum.uniq(values) == values and
         Enum.all?(values, &(is_binary(&1) and Regex.match?(@fingerprint, &1))) do
      []
    else
      [{field, "укажите от одного до четырёх уникальных отпечатков SHA-256"}]
    end
  end

  defp validate_store_url(field, url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil}}
      when host in ["rustore.ru", "www.rustore.ru"] ->
        []

      _ ->
        [{field, "укажите HTTPS-ссылку на RuStore"}]
    end
  end

  defp protect_published_package(changeset, %{published_version: nil, rustore_url: nil}),
    do: changeset

  defp protect_published_package(changeset, _app) do
    cond do
      changed?(changeset, :application_id) ->
        add_error(changeset, :application_id, "у опубликованного приложения package защищён")

      is_nil(get_field(changeset, :published_version)) and
          is_nil(get_field(changeset, :rustore_url)) ->
        add_error(changeset, :published_version, "сохраните последнее подтверждение публикации")

      true ->
        changeset
    end
  end
end
