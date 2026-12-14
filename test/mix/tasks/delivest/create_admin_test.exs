defmodule Mix.Tasks.Delivest.CreateAdminTest do
  use Delivest.DataCase, async: false

  import ExUnit.CaptureIO

  alias Delivest.Identity.Staffs
  alias Mix.Tasks.Delivest.CreateAdmin

  setup do
    names = ~w(ADMIN_LOGIN ADMIN_PASSWORD)
    original = Map.new(names, fn name -> {name, System.get_env(name)} end)

    on_exit(fn ->
      Enum.each(original, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)
  end

  test "uses the configured credentials and preserves the existing administrator on rerun" do
    login = "qa_bootstrap_admin"
    password = "Qa1!" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    System.put_env("ADMIN_LOGIN", login)
    System.put_env("ADMIN_PASSWORD", password)

    output = capture_io(fn -> assert CreateAdmin.run([]) == :ok end)
    refute output =~ password
    assert {:ok, staff} = Staffs.authenticate(login, password)

    System.put_env("ADMIN_PASSWORD", "QA-Replacement9!")
    assert capture_io(fn -> assert CreateAdmin.run([]) == :ok end) =~ "already exists"
    assert {:ok, %{id: existing_id}} = Staffs.authenticate(login, password)
    assert existing_id == staff.id
  end

  test "generates a password when ADMIN_PASSWORD is absent" do
    login = "qa_generated_admin"
    System.put_env("ADMIN_LOGIN", login)
    System.delete_env("ADMIN_PASSWORD")

    output = capture_io(fn -> assert CreateAdmin.run([]) == :ok end)
    assert [_, password] = Regex.run(~r/Generated admin password [^:]+: (\S+)/, output)
    assert byte_size(password) >= 24
    assert {:ok, _staff} = Staffs.authenticate(login, password)
  end
end
