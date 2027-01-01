defmodule Delivest.Release do
  @app :delivest
  require Delivest.MaintenanceTask

  alias Delivest.Repo
  alias Delivest.Repo.UiMigrationHistory
  alias Delivest.Identity.{RolePresets, Staff, Staffs}
  import Ecto.Query

  def migrate do
    Delivest.MaintenanceTask.scoped :release_migrate do
      migrate_impl()
    end
  end

  defp migrate_impl do
    load_app()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn started_repo ->
          if started_repo == Repo, do: UiMigrationHistory.prepare!(Repo)
          Ecto.Migrator.run(started_repo, :up, all: true)
        end)
    end
  end

  @doc "Exports the public Android registry from this installation to the local Node."
  def export_mobile_registry do
    Delivest.MaintenanceTask.scoped :release_export_mobile_registry do
      export_mobile_registry_impl()
    end
  end

  defp export_mobile_registry_impl do
    load_app()

    IO.puts("DELIVEST_MOBILE_REGISTRY=" <> Jason.encode!(Delivest.Mobile.Registry.snapshot()))
  end

  def rollback(repo, version) do
    Delivest.MaintenanceTask.scoped :release_rollback do
      rollback_impl(repo, version)
    end
  end

  defp rollback_impl(repo, version) do
    load_app()

    {:ok, _, _} =
      Ecto.Migrator.with_repo(repo, fn started_repo ->
        if started_repo == Repo, do: UiMigrationHistory.prepare!(Repo)
        Ecto.Migrator.run(started_repo, :down, to: version)
      end)
  end

  @doc "Host-only release RPC for feature availability; no staff route exposes this."
  def configure_feature(feature, scope, enabled, actor, opts \\ []) when is_list(opts) do
    Delivest.MaintenanceTask.scoped :release_configure_feature do
      configure_feature_impl(feature, scope, enabled, actor, opts)
    end
  end

  defp configure_feature_impl(feature, scope, enabled, actor, opts) do
    load_app()
    Delivest.Features.configure(feature, scope, enabled, Keyword.put(opts, :actor, actor))
  end

  @doc "Preview dependent features and a generation fingerprint before a host disable."
  def preview_feature_disable(feature, scope) do
    Delivest.MaintenanceTask.scoped :release_preview_feature_disable do
      preview_feature_disable_impl(feature, scope)
    end
  end

  defp preview_feature_disable_impl(feature, scope) do
    load_app()
    Delivest.Features.disable_preview(feature, scope)
  end

  def create_admin(login \\ nil, password \\ nil) do
    Delivest.MaintenanceTask.scoped :release_create_admin do
      create_admin_impl(login, password)
    end
  end

  defp create_admin_impl(login, password) do
    load_app()

    login = login || System.get_env("ADMIN_LOGIN") || "admin123"

    password =
      case password || System.get_env("ADMIN_PASSWORD") do
        value when is_binary(value) and value != "" -> value
        _ -> nil
      end

    Ecto.Migrator.with_repo(Repo, fn _repo ->
      Repo.transaction(fn ->
        role = ensure_admin_role()
        insert_admin_staff(login, password, role.id)
      end)
    end)
  end

  defp ensure_admin_role do
    case RolePresets.ensure_admin_role() do
      {:ok, role} ->
        role

      {:error, changeset} ->
        IO.puts("Failed to create admin role:")
        IO.puts(inspect(changeset.errors, pretty: true))
        Repo.rollback("failed to create admin role")
    end
  end

  defp insert_admin_staff(login, password, role_id) do
    case Repo.one(
           from s in Staff, where: s.role_id == ^role_id and is_nil(s.deleted_at), limit: 1
         ) do
      nil ->
        params = %{
          login: login,
          password: password || generate_admin_password(),
          role_id: role_id
        }

        case Staffs.system_create_staff(params) do
          {:ok, staff} ->
            IO.puts("Admin created: #{staff.login} (Role ID: #{role_id})")

            if is_nil(password) do
              IO.puts(
                "Generated admin password (save it now, it is not stored anywhere): #{params.password}"
              )
            end

            staff

          {:error, changeset} ->
            IO.puts("Failed to create admin staff:")
            IO.puts(inspect(changeset.errors, pretty: true))
            Repo.rollback("failed to create admin staff")
        end

      staff ->
        IO.puts("Admin staff '#{staff.login}' already exists.")
    end
  end

  def seed_roles do
    Delivest.MaintenanceTask.scoped :release_seed_roles do
      seed_roles_impl()
    end
  end

  defp seed_roles_impl do
    load_app()

    Ecto.Migrator.with_repo(Repo, fn _repo ->
      Enum.each(RolePresets.seed(), fn {result, name} -> IO.puts("-> #{result}: #{name}") end)
      IO.puts("Roles seeding completed.")
    end)
  end

  def storage_setup do
    Delivest.MaintenanceTask.scoped :release_storage_setup do
      storage_setup_impl()
    end
  end

  defp storage_setup_impl do
    load_app()

    Application.ensure_all_started(:ex_aws)

    buckets = [Delivest.Media.public_bucket(), Delivest.Media.private_bucket()] |> Enum.uniq()
    IO.puts("[Storage.Setup] Starting storage setup. Target buckets: #{inspect(buckets)}")

    Enum.each(buckets, &setup_bucket/1)
    IO.puts("[Storage.Setup] Storage setup completed.")
  end

  defp setup_bucket(bucket) do
    IO.puts("[Storage.Setup] Ensuring bucket '#{bucket}' exists...")

    case ExAws.S3.put_bucket(bucket, "") |> ExAws.request() do
      {:ok, _response} ->
        IO.puts("[Storage.Setup] Bucket '#{bucket}' successfully created.")
        configure_bucket_policy(bucket)

      {:error, error} ->
        error_str = inspect(error)

        if String.contains?(error_str, "BucketAlreadyOwnedByYou") or
             String.contains?(error_str, "BucketAlreadyExists") or
             String.contains?(error_str, "409") do
          IO.puts("[Storage.Setup] Bucket '#{bucket}' already exists.")
          configure_bucket_policy(bucket)
        else
          IO.puts("[Storage.Setup] Error creating bucket '#{bucket}': #{error_str}")
        end
    end
  end

  defp configure_bucket_policy(bucket) do
    if bucket == Delivest.Media.public_bucket(),
      do: apply_public_policy(bucket),
      else: skip_private_policy(bucket)
  end

  defp apply_public_policy(bucket) do
    IO.puts("[Storage.Setup] Applying public read policy to '#{bucket}/*'...")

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
        IO.puts("[Storage.Setup] Public policy successfully applied to '#{bucket}'.")

      {:error, error} ->
        IO.puts("[Storage.Setup] Failed to apply policy to '#{bucket}': #{inspect(error)}")
    end
  end

  defp skip_private_policy(bucket) do
    IO.puts("[Storage.Setup] Bucket '#{bucket}' is configured as private. Skipping policy.")
  end

  def setup do
    Delivest.MaintenanceTask.scoped :release_setup do
      setup_impl()
    end
  end

  defp setup_impl do
    migrate()
    storage_setup()
    seed_roles()
    create_admin()
  end

  @doc "Strict, repeatable initialization for an isolated managed installation."
  def setup_managed do
    Delivest.MaintenanceTask.scoped :release_setup_managed do
      setup_managed_impl()
    end
  end

  defp setup_managed_impl do
    password = System.get_env("ADMIN_PASSWORD")

    if not is_binary(password) or byte_size(password) < 24,
      do: raise("managed admin password is missing")

    migrate()
    managed_storage_setup!()
    {:ok, :ok, _} = seed_roles()
    {:ok, {:ok, _admin}, _} = create_admin(System.get_env("ADMIN_LOGIN") || "admin123", password)
    :ok
  end

  def check_managed_storage do
    Delivest.MaintenanceTask.scoped :release_check_managed_storage do
      check_managed_storage_impl()
    end
  end

  defp check_managed_storage_impl do
    result = Delivest.ManagedStorage.check!()
    IO.puts(Jason.encode!(result))
  rescue
    error in Delivest.ManagedStorage.ProbeError ->
      IO.puts(Jason.encode!(%{storage_error: error.stage}))
  end

  defp managed_storage_setup! do
    Application.ensure_all_started(:ex_aws)

    for bucket <- Enum.uniq([Delivest.Media.public_bucket(), Delivest.Media.private_bucket()]) do
      case ExAws.S3.put_bucket(bucket, "") |> ExAws.request() do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          if not String.contains?(inspect(reason), "BucketAlreadyOwnedByYou") and
               not String.contains?(inspect(reason), "BucketAlreadyExists") and
               not String.contains?(inspect(reason), "409"),
             do: raise("managed bucket creation failed")
      end
    end

    bucket = Delivest.Media.public_bucket()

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

    case ExAws.S3.put_bucket_policy(bucket, Jason.encode!(policy)) |> ExAws.request() do
      {:ok, _} -> :ok
      _ -> raise("managed public bucket policy failed")
    end

    case Delivest.PublicSite.put(Delivest.PublicSite.current()) do
      :ok -> :ok
      _ -> raise("managed bucket CORS failed")
    end
  end

  defp generate_admin_password do
    random = :crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false)
    "Aa1!" <> random
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.ensure_all_started(:ssl)
    Application.load(@app)

    for app <- [:logger, :jason, :ecto, :ecto_sql, :postgrex, :ex_aws, :ex_aws_s3] do
      Application.ensure_all_started(app)
    end

    case Repo.start_link() do
      {:ok, _pid} -> {:ok, :started}
      {:error, {:already_started, _pid}} -> {:ok, :already_started}
      error -> error
    end
  end
end
