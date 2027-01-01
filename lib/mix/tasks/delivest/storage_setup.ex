defmodule Mix.Tasks.Delivest.StorageSetup do
  use Boundary, top_level?: true, check: [in: false, out: false]

  @moduledoc """
  Automatically creates S3 / SeaweedFS buckets and applies public policies to public buckets.
  """
  use Mix.Task
  require Delivest.MaintenanceTask
  require Logger

  @shortdoc "Creates S3/SeaweedFS public and private buckets"

  def run(args) do
    Delivest.MaintenanceTask.scoped :storage_setup do
      run_authorized(args)
    end
  end

  defp run_authorized(_args) do
    Mix.Task.run("app.start")

    buckets = [Delivest.Media.public_bucket(), Delivest.Media.private_bucket()] |> Enum.uniq()

    Logger.info("[Storage.Setup] Starting storage setup. Target buckets: #{inspect(buckets)}")

    Enum.each(buckets, &setup_bucket/1)

    Logger.info("[Storage.Setup] Storage setup completed.")
  end

  defp setup_bucket(bucket) do
    Logger.info("[Storage.Setup] Ensuring bucket '#{bucket}' exists...")

    case ExAws.S3.put_bucket(bucket, "") |> ExAws.request() do
      {:ok, _response} ->
        Logger.info("[Storage.Setup] Bucket '#{bucket}' successfully created.")
        configure_bucket_policy(bucket)

      {:error, error} ->
        error_str = inspect(error)

        if String.contains?(error_str, "BucketAlreadyOwnedByYou") or
             String.contains?(error_str, "BucketAlreadyExists") or
             String.contains?(error_str, "409") do
          Logger.info("[Storage.Setup] Bucket '#{bucket}' already exists.")
          configure_bucket_policy(bucket)
        else
          Logger.error("[Storage.Setup] Error creating bucket '#{bucket}': #{error_str}")
        end
    end
  end

  defp configure_bucket_policy(bucket) do
    if bucket == Delivest.Media.public_bucket(),
      do: apply_public_policy(bucket),
      else: skip_private_policy(bucket)
  end

  defp apply_public_policy(bucket) do
    Logger.info("[Storage.Setup] Applying public read policy to '#{bucket}/*'...")

    policy = %{
      "Version" => "2012-10-17",
      "Statement" => [
        %{
          "Sid" => "PublicReadGetObject",
          "Effect" => "Allow",
          "Principal" => "*",
          "Action" => ["s3:GetObject"],
          "Resource" => ["arn:aws:s3:::#{bucket}/*"]
        }
      ]
    }

    policy_json = Jason.encode!(policy)

    case ExAws.S3.put_bucket_policy(bucket, policy_json) |> ExAws.request() do
      {:ok, _response} ->
        Logger.info("[Storage.Setup] Public policy successfully applied to '#{bucket}'.")

      {:error, error} ->
        Logger.error("[Storage.Setup] Failed to apply policy to '#{bucket}': #{inspect(error)}")
    end
  end

  defp skip_private_policy(bucket) do
    Logger.info("[Storage.Setup] Bucket '#{bucket}' is configured as private. Skipping policy.")
  end
end
