defmodule Delivest.SiteSnapshot.Storage do
  @moduledoc "Storage boundary for snapshot media. The test adapter can be local and read only."

  @callback get(String.t(), String.t()) :: {:ok, binary()} | {:error, term()}
  @callback put(String.t(), String.t(), binary(), String.t()) :: :ok | {:error, term()}
  @callback delete(String.t(), String.t()) :: :ok | {:error, term()}
  @callback exists?(String.t(), String.t()) :: boolean()

  def get(bucket, key), do: adapter().get(bucket, key)
  def put(bucket, key, body, type), do: adapter().put(bucket, key, body, type)
  def delete(bucket, key), do: adapter().delete(bucket, key)
  def exists?(bucket, key), do: adapter().exists?(bucket, key)

  defp adapter do
    Application.get_env(:delivest, :site_snapshot_storage, __MODULE__.S3)
  end

  defmodule S3 do
    @moduledoc false
    @behaviour Delivest.SiteSnapshot.Storage

    def get(bucket, key) do
      case ExAws.S3.get_object(bucket, key) |> ExAws.request() do
        {:ok, %{body: body}} -> {:ok, body}
        {:error, reason} -> {:error, reason}
      end
    end

    def put(bucket, key, body, type) do
      case ExAws.S3.put_object(bucket, key, body, content_type: type) |> ExAws.request() do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end

    def delete(bucket, key) do
      case ExAws.S3.delete_object(bucket, key) |> ExAws.request() do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end

    def exists?(bucket, key) do
      match?({:ok, _}, ExAws.S3.head_object(bucket, key) |> ExAws.request())
    end
  end
end
