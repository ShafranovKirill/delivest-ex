defmodule Delivest.ManagedStorage do
  @moduledoc "Checks both the internal S3 service and public HTTPS media route."

  alias Delivest.Media

  defmodule ProbeError do
    defexception [:stage]

    @impl true
    def message(%{stage: stage}), do: "managed storage check failed at #{stage}"
  end

  def check! do
    adapter = Application.get_env(:delivest, :managed_storage_probe_adapter, __MODULE__)
    adapter.run!()
  end

  def run! do
    key = "checks/#{Ecto.UUID.generate()}"
    public = Media.public_bucket()
    private = Media.private_bucket()
    body = "delivest-storage-probe"
    uploaded_body = "delivest-public-upload-probe"

    try do
      request!(ExAws.S3.put_object(public, key, body), :public_internal_put)
      request!(ExAws.S3.put_object(private, key, body), :private_internal_put)

      with {:ok, public_url} <- Media.generate_public_url(public, key),
           {:ok, upload_url} <- Media.generate_upload_url(public, key),
           {:ok, private_url} <- Media.generate_download_url(private, key) do
        {upload_status, _} = http!(:put, upload_url, :public_signed_put, uploaded_body)
        unless upload_status in 200..299, do: fail!(:public_signed_put)

        {public_status, public_body} = http!(:get, public_url, :public_get)

        unless public_status in 200..299 and public_body == uploaded_body,
          do: fail!(:public_get)

        {private_status, private_body} = http!(:get, private_url, :private_signed_get)

        unless private_status in 200..299 and private_body == body,
          do: fail!(:private_signed_get)

        case http!(:get, strip_signature(private_url), :private_anonymous_get) do
          {status, _} when status in [401, 403, 404] -> :ok
          _ -> fail!(:private_anonymous_get)
        end

        %{
          "public_upload" => true,
          "public_read" => true,
          "private_signed" => true,
          "internal_endpoint" => true
        }
      else
        _ -> fail!(:media_url)
      end
    after
      # Each cleanup is independent: a failed public delete must not skip the
      # private bucket, nor replace the failure from the probe itself.
      cleanup(public, key)
      cleanup(private, key)
    end
  end

  defp cleanup(bucket, key) do
    try do
      delete =
        Application.get_env(:delivest, :managed_storage_cleanup_fun, fn bucket, key ->
          ExAws.S3.delete_object(bucket, key) |> ExAws.request()
        end)

      delete.(bucket, key)
    rescue
      _ -> :error
    end
  end

  defp request!(operation, stage) do
    case ExAws.request(operation) do
      {:ok, _} -> :ok
      _ -> fail!(stage)
    end
  end

  defp http!(method, url, stage, body \\ nil) do
    if URI.parse(url).scheme != "https", do: fail!(:media_url)

    options = [
      method: method,
      url: url,
      body: body,
      retry: false,
      redirect: false,
      receive_timeout: 10_000
    ]

    adapter = Application.get_env(:delivest, :managed_storage_http_adapter, Req)

    options =
      Keyword.merge(options, Application.get_env(:delivest, :managed_storage_req_options, []))

    case adapter.request(options) do
      {:ok, %{status: status, body: response_body}} -> {status, response_body}
      _ -> fail!(stage)
    end
  end

  defp fail!(stage), do: raise(ProbeError, stage: stage)

  defp strip_signature(url) do
    parsed = URI.parse(url)
    URI.to_string(%{parsed | query: nil})
  end
end
