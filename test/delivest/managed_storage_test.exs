defmodule Delivest.ManagedStorageTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Delivest.ManagedStorage
  alias Delivest.ManagedStorageHttpProbe
  alias Delivest.ManagedStorageBadHttpProbe

  setup do
    old_media = Application.get_env(:delivest, Delivest.Media)
    old_adapter = Application.get_env(:delivest, :managed_storage_http_adapter)
    old_cleanup = Application.get_env(:delivest, :managed_storage_cleanup_fun)

    Application.put_env(
      :delivest,
      Delivest.Media,
      old_media
      |> Keyword.put(:public_host, "media.example.org")
      |> Keyword.put(:public_scheme, "https://")
      |> Keyword.put(:public_port, 443)
    )

    Application.put_env(:delivest, :managed_storage_http_adapter, ManagedStorageHttpProbe)

    Req.Test.stub(Delivest.S3Stub, fn conn -> Plug.Conn.send_resp(conn, 200, "") end)

    on_exit(fn ->
      Application.put_env(:delivest, Delivest.Media, old_media)
      Application.put_env(:delivest, :managed_storage_http_adapter, old_adapter)

      if is_nil(old_cleanup),
        do: Application.delete_env(:delivest, :managed_storage_cleanup_fun),
        else: Application.put_env(:delivest, :managed_storage_cleanup_fun, old_cleanup)
    end)

    :ok
  end

  test "checks real internal operations and public signed and anonymous routes" do
    assert %{
             "public_upload" => true,
             "public_read" => true,
             "private_signed" => true,
             "internal_endpoint" => true
           } = ManagedStorage.run!()

    assert_received {:public_request, :put, "media.example.org", _, _}
    assert_received {:public_request, :get, "media.example.org", _, _}
  end

  test "matching HTTP status with wrong object body fails readiness" do
    Application.put_env(:delivest, :managed_storage_http_adapter, ManagedStorageBadHttpProbe)

    result = capture_io(&Delivest.Release.check_managed_storage/0)
    assert Jason.decode!(result) == %{"storage_error" => "public_get"}
  end

  test "private cleanup still runs when public cleanup raises" do
    owner = self()

    Application.put_env(:delivest, :managed_storage_cleanup_fun, fn bucket, _key ->
      send(owner, {:cleanup, bucket})
      if bucket == Delivest.Media.public_bucket(), do: raise("public cleanup failed")
      :ok
    end)

    assert %{"public_read" => true} = ManagedStorage.run!()
    public = Delivest.Media.public_bucket()
    private = Delivest.Media.private_bucket()
    assert_received {:cleanup, ^public}
    assert_received {:cleanup, ^private}
  end

  test "managed bootstrap rejects missing stable admin password before migration" do
    old = System.get_env("ADMIN_PASSWORD")
    System.delete_env("ADMIN_PASSWORD")

    on_exit(fn ->
      if old, do: System.put_env("ADMIN_PASSWORD", old), else: System.delete_env("ADMIN_PASSWORD")
    end)

    assert_raise RuntimeError,
                 ~r/managed admin password is missing/,
                 &Delivest.Release.setup_managed/0
  end
end
