defmodule Delivest.Media do
  alias Delivest.Media.{File, Thumbnails}
  alias Delivest.Repo

  @doc "Read-only metadata for snapshot storage auditing."
  def snapshot_audit_files, do: Repo.all(File)

  @doc "Store public media metadata after snapshot ownership preflight."
  def snapshot_put_file(item, key) do
    if not Repo.in_transaction?(),
      do: raise(ArgumentError, "snapshot media requires a transaction")

    if item["is_private"] != false, do: raise(ArgumentError, "snapshot media must be public")

    old = Repo.get(File, item["id"])

    attrs =
      item
      |> Map.take(~w(original_name mime_type size context owner_id is_private))
      |> Map.merge(%{"bucket" => public_bucket(), "key" => key})

    changes = File.changeset(old || %File{id: item["id"]}, attrs)

    changes =
      if old && old.key != key do
        changes
        |> Ecto.Changeset.put_change(:thumb_key, nil)
        |> Ecto.Changeset.put_change(:variant_keys, %{})
      else
        changes
      end

    Repo.insert_or_update(changes)
  end

  @spec generate_upload_url(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def generate_upload_url(bucket, key) do
    public_config = get_public_config()
    ExAws.S3.presigned_url(public_config, :put, bucket, key, expires_in: 900)
  end

  @spec generate_download_url(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def generate_download_url(bucket, key) do
    public_config = get_public_config()
    ExAws.S3.presigned_url(public_config, :get, bucket, key, expires_in: 900)
  end

  @spec generate_public_url(String.t(), String.t()) :: {:ok, String.t()}
  def generate_public_url(bucket, key) do
    public_config = get_public_config()

    default_port =
      (public_config.scheme == "https://" and public_config.port == 443) or
        (public_config.scheme == "http://" and public_config.port == 80)

    port =
      if public_config.port in [nil, ""] or default_port, do: "", else: ":#{public_config.port}"

    url = "#{public_config.scheme}#{public_config.host}#{port}/#{bucket}/#{key}"

    {:ok, url}
  end

  def prepare_upload(group_name, context, filename, opts \\ []) do
    is_private = Keyword.get(opts, :is_private, !Keyword.get(opts, :public, false))

    bucket =
      if is_private,
        do: private_bucket(),
        else: public_bucket()

    ext = Path.extname(filename)
    unique_name = "#{Ecto.UUID.generate()}_#{System.system_time(:millisecond)}#{ext}"
    key = "#{context}/#{group_name}/#{unique_name}"

    with {:ok, presigned_url} <- generate_upload_url(bucket, key),
         {:ok, download_url} <- generate_url_by_flag(bucket, key, is_private) do
      {:ok,
       %{
         bucket: bucket,
         key: key,
         is_private: is_private,
         url_for_saved_entry: download_url,
         url: presigned_url,
         presigned_url: presigned_url
       }}
    end
  end

  @spec get_url(String.t() | nil) :: String.t() | nil
  def get_url(nil), do: nil

  def get_url(media_id) when is_binary(media_id) do
    case Repo.get(File, media_id) do
      %File{key: key, bucket: bucket, is_private: is_private} ->
        case generate_url_by_flag(bucket, key, is_private) do
          {:ok, url} -> url
          {:error, _reason} -> nil
        end

      nil ->
        nil
    end
  end

  @spec get_url_from_file(File.t() | term()) :: String.t() | nil
  def get_url_from_file(%File{key: key, bucket: bucket, is_private: is_private}) do
    case generate_url_by_flag(bucket, key, is_private) do
      {:ok, url} -> url
      {:error, _reason} -> nil
    end
  end

  def get_url_from_file(_), do: nil

  @spec thumb_url_from_file(File.t() | term()) :: String.t() | nil
  def thumb_url_from_file(%File{thumb_key: key, bucket: bucket} = file) when is_binary(key) do
    case generate_url_by_flag(bucket, key, file.is_private) do
      {:ok, url} -> url
      {:error, _reason} -> nil
    end
  end

  def thumb_url_from_file(file), do: get_url_from_file(file)

  @spec photo_variants_from_file(File.t() | term()) :: [map()]
  def photo_variants_from_file(
        %File{context: :product, is_private: false, variant_keys: variants} = file
      ) do
    for {_size, %{"key" => key, "width" => width}} <- variants || %{},
        is_binary(key) and key != "" and is_integer(width) and width > 0,
        {:ok, url} <- [generate_url_by_flag(file.bucket, key, file.is_private)] do
      %{url: url, width: width}
    end
    |> Enum.sort_by(& &1.width)
    |> Enum.uniq_by(& &1.width)
  end

  def photo_variants_from_file(_), do: []

  defp generate_url_by_flag(bucket, key, true = _is_private),
    do: generate_download_url(bucket, key)

  defp generate_url_by_flag(bucket, key, false = _is_private),
    do: generate_public_url(bucket, key)

  def private_bucket do
    Application.get_env(:delivest, Delivest.Media)[:private_bucket] || "delivest-private"
  end

  def public_bucket do
    Application.get_env(:delivest, Delivest.Media)[:public_bucket] || "delivest"
  end

  defp get_public_config do
    config = ExAws.Config.new(:s3)
    media_conf = Application.get_env(:delivest, Delivest.Media, [])

    host = media_conf[:public_host] || config.host

    port =
      if Keyword.has_key?(media_conf, :public_port),
        do: media_conf[:public_port],
        else: config.port

    scheme = media_conf[:public_scheme] || config.scheme

    port =
      if (scheme == "https://" and port == 443) or (scheme == "http://" and port == 80),
        do: nil,
        else: port

    %{config | scheme: scheme, host: host, port: port}
  end

  @spec create_file(map()) :: {:ok, File.t()} | {:error, Ecto.Changeset.t()}
  def create_file(attrs) do
    with {:ok, file} <- %File{} |> File.changeset(attrs) |> Repo.insert() do
      Thumbnails.enqueue(file)
      {:ok, file}
    end
  end

  @spec delete_file(File.t()) :: {:ok, File.t()} | {:error, term()}
  def delete_file(%File{} = file) do
    with :ok <- Thumbnails.delete(file),
         {:ok, _} <- ExAws.S3.delete_object(file.bucket, file.key) |> ExAws.request() do
      Repo.delete(file)
    end
  end

  @spec get_file(binary() | nil) :: File.t() | nil
  def get_file(nil), do: nil

  def get_file(id) do
    Repo.get(File, id)
  end

  def delete_file_by_key(key) do
    case Repo.get_by(File, key: key) do
      %File{} = file -> delete_file(file)
      nil -> {:ok, nil}
    end
  end
end
