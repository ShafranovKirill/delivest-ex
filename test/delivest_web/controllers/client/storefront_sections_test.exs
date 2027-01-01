defmodule DelivestWeb.Client.StorefrontSectionsTest do
  use DelivestWeb.ConnCase, async: false

  import Delivest.Factory

  alias Delivest.Repo
  alias Delivest.Identity.Branch.BranchInfo
  alias Delivest.Integrations.Crm.BranchSettings
  alias Delivest.Integrations.Frontpad

  setup do
    Cachex.clear(:storefront_cache)
    :ok
  end

  test "menu fixture preserves its public projection and validators across cache hits", %{
    conn: conn
  } do
    branch = insert(:branch, is_active: true)
    category = insert(:category, name: "Stage one menu")
    product = insert_branch_product(branch.id, category: category, price: 12_345)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    refresh_worker()

    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    {cold, cold_metrics} = measure_request(fn -> get(conn, path) end)
    {warm, warm_metrics} = measure_request(fn -> conn |> recycle() |> get(path) end)
    assert warm_metrics.sql <= cold_metrics.sql
    body = json_response(cold, 200)
    category_id = category.id
    product_id = product.id

    assert %{
             "data" => [
               %{
                 "id" => ^category_id,
                 "name" => "Stage one menu",
                 "products" => [%{"id" => ^product_id, "price" => 12_345, "stopped" => false}]
               }
             ]
           } = body

    assert_section_contract(body)
    warm_body = json_response(warm, 200)
    assert Map.delete(warm_body, "valid_until") == Map.delete(body, "valid_until")

    for {response, payload} <- [{cold, body}, {warm, warm_body}] do
      assert [valid_until] = get_resp_header(response, "x-storefront-valid-until")
      assert {:ok, _, 0} = DateTime.from_iso8601(valid_until)
      assert {:ok, _, 0} = DateTime.from_iso8601(payload["valid_until"])
    end

    assert [etag] = get_resp_header(cold, "etag")
    assert get_resp_header(warm, "etag") == [etag]
    assert get_resp_header(warm, "cache-control") == ["public, no-cache, must-revalidate"]

    conditional = conn |> recycle() |> put_req_header("if-none-match", etag) |> get(path)
    assert conditional.status == 304
    assert conditional.resp_body == ""
    assert get_resp_header(conditional, "etag") == [etag]

    if System.get_env("DELIVEST_STAGE_ONE_MEASURE") == "1" do
      IO.puts("stage one menu: #{Jason.encode!(%{cold: cold_metrics, warm: warm_metrics})}")
    end
  end

  defp measure_request(request) do
    counter = :atomics.new(1, [])
    handler = {__MODULE__, self()}
    config = {self(), counter}

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        &__MODULE__.count_request_sql/4,
        config
      )

    try do
      {microseconds, response} = :timer.tc(request)
      {response, %{sql: :atomics.get(counter, 1), microseconds: microseconds}}
    after
      :telemetry.detach(handler)
    end
  end

  @doc false
  def count_request_sql(_event, _measurements, _metadata, {owner, counter}) do
    if owner == self() or owner in Process.get(:"$callers", []) do
      :atomics.add(counter, 1, 1)
    end
  end

  test "legacy REST, section and bootstrap share the same public projections", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert_branch_product(branch.id, category: category, price: 12_345)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    media =
      Repo.insert!(%Delivest.Media.File{
        bucket: "delivest",
        key: "stock/projection-#{branch.id}.png",
        original_name: "projection.png",
        mime_type: "image/png",
        size: 100,
        context: :stock,
        owner_id: staff.id,
        is_private: false
      })

    assert {:ok, _story} =
             Delivest.Net.Stocks.create_stock(staff, branch.id, %{
               "text" => "Visible story",
               "media_id" => media.id,
               "is_active" => true,
               "product_id" => product.id
             })

    refresh_worker()

    bootstrap =
      conn
      |> get("/client/storefront/v1/bootstrap?slug=#{branch.slug}&locale=ru")
      |> json_response(200)

    routes = [
      {"branches", "/client/branches"},
      {"franchise", "/client/franchise"},
      {"menu", "/client/branches/#{branch.id}/menu"},
      {"stories", "/client/#{branch.id}/stocks"},
      {"advertising", "/client/branches/#{branch.id}/advertising/config"}
    ]

    for {section, route} <- routes do
      path = "/client/storefront/v1/sections/#{section}?branch_id=#{branch.id}&locale=ru"
      response = conn |> recycle() |> get(path)
      data = json_response(response, 200)["data"]

      legacy =
        conn
        |> recycle()
        |> put_req_header("accept-language", "ru")
        |> get(route)
        |> json_response(200)

      assert legacy["data"] == data

      if section == "branches" do
        assert Enum.find(data, &(&1["id"] == branch.id)) == bootstrap["selected_branch"]
      else
        assert bootstrap[section] == data
      end

      assert [etag] = get_resp_header(response, "etag")

      assert conn
             |> recycle()
             |> put_req_header("if-none-match", etag)
             |> get(path)
             |> Map.fetch!(:status) == 304
    end

    assert [%{"text" => "Visible story", "product_slug" => slug}] = bootstrap["stories"]
    assert slug == product.slug
  end

  test "a shared story never discloses an unavailable product in REST, section or bootstrap", %{
    conn: conn
  } do
    alias Delivest.{Net, Relations}

    a = insert(:branch, is_active: true)
    b = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert_branch_product(a.id, category: category, slug: "story-private")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

    for branch <- [a, b] do
      {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    end

    media = story_media(a, staff)

    {:ok, stock} =
      Net.create_stock(staff, a.id, %{
        "media_id" => media.id,
        "text" => "Shared",
        "product_id" => product.id
      })

    {:ok, _} = Relations.create_relation(Repo, "Branch", b.id, "Stock", stock.id)
    refresh_worker()

    for {branch, slug} <- [{a, product.slug}, {b, nil}] do
      rest = conn |> recycle() |> get("/client/#{branch.id}/stocks") |> json_response(200)

      section =
        conn
        |> recycle()
        |> get("/client/storefront/v1/sections/stories?branch_id=#{branch.id}")
        |> json_response(200)

      bootstrap =
        conn
        |> recycle()
        |> get("/client/storefront/v1/bootstrap?slug=#{branch.slug}")
        |> json_response(200)

      assert [%{"text" => "Shared", "product_slug" => ^slug}] = rest["data"]
      assert section["data"] == rest["data"]
      assert bootstrap["stories"] == rest["data"]
      assert bootstrap["revisions"]["stories"] == section["revision"]
    end

    assert [%{product: nil, product_id: nil}] = Net.list_stocks_for_branch(b.id)
    assert [%{product: nil}] = Net.list_staff_stocks_for_branch(staff, b.id)

    path = "/client/storefront/v1/sections/stories?branch_id=#{a.id}"
    [etag] = conn |> recycle() |> get(path) |> get_resp_header("etag")
    category |> Ecto.Changeset.change(is_active: false) |> Repo.update!()
    refresh_worker()

    changed =
      conn
      |> recycle()
      |> put_req_header("if-none-match", etag)
      |> get(path)
      |> json_response(200)

    assert [%{"text" => "Shared", "product_slug" => nil}] = changed["data"]
    assert [%{product: nil, product_id: nil}] = Net.list_stocks_for_branch(a.id)

    manifest =
      conn
      |> recycle()
      |> get("/client/storefront/v1/manifest?branch_id=#{a.id}")
      |> json_response(200)

    assert manifest["revisions"]["stories"] == changed["revision"]
  end

  defp story_media(branch, staff) do
    Repo.insert!(%Delivest.Media.File{
      bucket: "delivest",
      key: "stock/shared-#{branch.id}.png",
      original_name: "shared.png",
      mime_type: "image/png",
      size: 100,
      context: :stock,
      owner_id: staff.id,
      is_private: false
    })
  end

  test "CRM route changes menu revision, section ETag and manifest", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    category = insert(:category)

    combo =
      insert_branch_product(branch.id, category: category, is_combo: true, slug: "crm-combo")

    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))

    {:ok, _} =
      Delivest.Net.create_stock(staff, branch.id, %{
        "media_id" => story_media(branch, staff).id,
        "text" => "Combo",
        "product_id" => combo.id
      })

    refresh_worker()

    bootstrap_path = "/client/storefront/v1/bootstrap?slug=#{branch.slug}"
    section_path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}"
    manifest_path = "/client/storefront/v1/manifest?branch_id=#{branch.id}"

    initial = conn |> get(bootstrap_path) |> json_response(200)
    assert [%{"product_slug" => "crm-combo"}] = initial["stories"]
    assert Enum.any?(Enum.flat_map(initial["menu"], & &1["products"]), &(&1["id"] == combo.id))
    first = conn |> recycle() |> get(section_path)
    [old_tag] = get_resp_header(first, "etag")
    manifest = conn |> recycle() |> get(manifest_path) |> json_response(200)
    assert manifest["revisions"]["menu"] == initial["revisions"]["menu"]

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      crm: %BranchSettings{
        enabled: true,
        provider: :frontpad,
        sources: ["app"],
        frontpad: %Frontpad.Settings{api_key: "test", affiliate: "3"}
      }
    })

    Cachex.del(:branch_cache, branch.id)
    refresh_worker()

    changed = conn |> recycle() |> get(bootstrap_path) |> json_response(200)
    assert [%{"product_slug" => nil}] = changed["stories"]
    refute Enum.any?(Enum.flat_map(changed["menu"], & &1["products"]), &(&1["id"] == combo.id))
    refute changed["revisions"]["menu"] == initial["revisions"]["menu"]

    new_manifest = conn |> recycle() |> get(manifest_path) |> json_response(200)
    assert new_manifest["revisions"]["menu"] == changed["revisions"]["menu"]

    response =
      conn
      |> recycle()
      |> put_req_header("if-none-match", old_tag)
      |> get(section_path)

    assert response.status == 200
    refute get_resp_header(response, "etag") == [old_tag]

    refute Enum.any?(
             Enum.flat_map(json_response(response, 200)["data"], & &1["products"]),
             &(&1["id"] == combo.id)
           )
  end

  test "responsive photo variants reach bootstrap, section and direct product", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert(:product, category_id: category.id)

    media =
      Repo.insert!(%Delivest.Media.File{
        bucket: "delivest",
        key: "product/variant-test.png",
        original_name: "variant-test.png",
        mime_type: "image/png",
        size: 100,
        context: :product,
        owner_id: product.id,
        is_private: false,
        thumb_key: "product/variant-test_thumb.webp",
        variant_keys: %{
          "192" => %{"key" => "product/variant-test_thumb_v2_192.webp", "width" => 192}
        }
      })

    product = product |> Ecto.Changeset.change(media_id: media.id) |> Repo.update!()
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    refresh_worker()

    bootstrap =
      conn |> get("/client/storefront/v1/bootstrap?slug=#{branch.slug}") |> json_response(200)

    section =
      conn
      |> recycle()
      |> get("/client/storefront/v1/sections/menu?branch_id=#{branch.id}")
      |> json_response(200)

    direct =
      conn
      |> recycle()
      |> get("/client/branches/#{branch.id}/products/#{product.id}")
      |> json_response(200)

    for offer <- [
          hd(hd(bootstrap["menu"])["products"]),
          hd(hd(section["data"])["products"]),
          direct["data"]
        ] do
      assert offer["photo_url"] =~ "/delivest/product/variant-test_thumb.webp"
      assert [%{"url" => url, "width" => 192}] = offer["photo_variants"]
      assert url =~ "/delivest/product/variant-test_thumb_v2_192.webp"
    end
  end

  test "conditional menu response is empty and scoped by locale and branch", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    other = insert(:branch, is_active: true)
    refresh_worker()
    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    first = get(conn, path)
    first_body = json_response(first, 200)
    assert is_list(first_body["data"])
    assert_section_contract(first_body)
    [tag] = get_resp_header(first, "etag")
    assert get_resp_header(first, "cache-control") == ["public, no-cache, must-revalidate"]

    conditional =
      first |> recycle() |> put_req_header("if-none-match", ~s("other", #{tag})) |> get(path)

    assert conditional.status == 304
    assert conditional.resp_body == ""
    assert get_resp_header(conditional, "etag") == [tag]
    assert get_resp_header(conditional, "x-storefront-valid-until") != []

    weak = String.replace_prefix(tag, "W/", "")

    assert first
           |> recycle()
           |> put_req_header("if-none-match", weak)
           |> get(path)
           |> Map.get(:status) == 304

    assert first
           |> recycle()
           |> put_req_header("if-none-match", "*")
           |> get(path)
           |> Map.get(:status) == 304

    english =
      first
      |> recycle()
      |> put_req_header("if-none-match", tag)
      |> get(String.replace(path, "locale=ru", "locale=en"))

    assert english.status == 200
    assert get_resp_header(english, "etag") != [tag]

    second =
      first
      |> recycle()
      |> put_req_header("if-none-match", tag)
      |> get(String.replace(path, branch.id, other.id))

    assert second.status == 200
    assert get_resp_header(second, "etag") != [tag]
  end

  test "menu change returns new content and validator", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert(:product, category_id: category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    refresh_worker()
    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    first = get(conn, path)

    assert Enum.any?(json_response(first, 200)["data"], fn category ->
             Enum.any?(category["products"], &(&1["id"] == product.id))
           end)

    [tag] = get_resp_header(first, "etag")

    Repo.insert!(%Delivest.Net.ProductStop{
      branch_id: branch.id,
      product_id: product.id,
      source: "manual"
    })

    refresh_worker()
    second = first |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert second.status == 200
    assert get_resp_header(second, "etag") != [tag]

    assert Enum.any?(json_response(second, 200)["data"], fn category ->
             Enum.any?(category["products"], &(&1["id"] == product.id and &1["stopped"]))
           end)
  end

  test "stop snapshot reuses active stops without crossing branch scope" do
    branch = insert(:branch, is_active: true)
    other = insert(:branch, is_active: true)
    product = insert(:product)
    group = Repo.insert!(%Delivest.Net.ModifierGroup{name: "Extras"})
    modifier = Repo.insert!(%Delivest.Net.Modifier{group_id: group.id, name: "Extra"})
    future = DateTime.utc_now() |> DateTime.add(60, :second) |> DateTime.truncate(:second)

    Repo.insert!(%Delivest.Net.ProductStop{
      branch_id: branch.id,
      product_id: product.id,
      source: "manual",
      until: future
    })

    Repo.insert!(%Delivest.Net.ModifierStop{
      branch_id: other.id,
      modifier_id: modifier.id,
      until: future
    })

    snapshot = Delivest.Storefront.PublicOffers.stop_snapshot(branch.id)
    assert MapSet.member?(snapshot.products, product.id)
    refute MapSet.member?(snapshot.modifiers, modifier.id)
    assert snapshot.boundary == future

    other_snapshot = Delivest.Storefront.PublicOffers.stop_snapshot(other.id)
    refute MapSet.member?(other_snapshot.products, product.id)
    assert MapSet.member?(other_snapshot.modifiers, modifier.id)
  end

  test "stop expiring between its snapshot and promotion read remains a stale boundary" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    expired_during_build = DateTime.add(now, -1, :second)
    future_promotion = DateTime.add(now, 60, :second)

    assert Delivest.Storefront.menu_boundary(
             expired_during_build,
             [future_promotion, DateTime.add(now, -60, :second)],
             now
           ) == expired_during_build
  end

  test "inactive branch and invalid section never return 304", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    refresh_worker()
    path = "/client/storefront/v1/sections/stories?branch_id=#{branch.id}"
    [tag] = conn |> get(path) |> get_resp_header("etag")
    branch |> Ecto.Changeset.change(is_active: false) |> Repo.update!()
    refresh_worker()
    inactive = conn |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert json_response(inactive, 404)["error"] == "branch_not_found"
    assert get_resp_header(inactive, "cache-control") == ["no-store"]

    assert conn
           |> recycle()
           |> get("/client/storefront/v1/sections/menu?branch_id=bad")
           |> json_response(400)

    assert conn
           |> recycle()
           |> get("/client/storefront/v1/sections/unknown")
           |> json_response(404)
  end

  test "menu retries an unannounced branches change before committing", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    assert_dependency_retry(conn, branch.id, "menu", ~s(FROM "product_stops"), {"branches", "*"})
  end

  test "stories retry an unannounced menu change before committing", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    assert_dependency_retry(conn, branch.id, "stories", ~s(FROM "stocks"), {"menu", branch.id})
  end

  defp assert_dependency_retry(conn, id, section, source, {dependency, scope}) do
    refresh_worker()
    path = "/client/storefront/v1/sections/#{section}?branch_id=#{id}&locale=ru"
    old = conn |> get(path) |> json_response(200) |> Map.fetch!("revision")

    key = fn
      "menu", revision -> {:menu, id, "ru", revision}
      "stories", revision -> {:stories, id, revision}
    end

    assert {:ok, true} = Cachex.del(:storefront_cache, key.(section, old))
    handler = {__MODULE__, self(), :dependency}
    on_exit(fn -> :telemetry.detach(handler) end)

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        &__MODULE__.pause_projection/4,
        {self(), source, section, :atomics.new(1, [])}
      )

    task = Task.async(fn -> conn |> recycle() |> get(path) |> json_response(200) end)
    assert_receive {:loading, loader}, 5_000

    try do
      # Keep the ETS snapshot unchanged until retry_stale itself refreshes it.
      Repo.query!("SELECT storefront_record_revision($1, $2)", [dependency, scope])
    after
      send(loader, :resume_projection)
    end

    result = Task.await(task, 10_000)
    assert_received :checked_projection
    assert_received :checked_projection
    refute_received :checked_projection
    assert result["revision"] != old
    assert {:ok, false} = Cachex.exists?(:storefront_cache, key.(section, old))
    assert {:ok, true} = Cachex.exists?(:storefront_cache, key.(section, result["revision"]))
  end

  @doc false
  def pause_projection(_, _, %{query: query, params: params}, {owner, source, section, gate}) do
    if String.contains?(query, "storefront_revision_check") and
         match?([[^section | _], _], params),
       do: send(owner, :checked_projection)

    if String.contains?(query, source) and :atomics.compare_exchange(gate, 1, 0, 1) == :ok do
      send(owner, {:loading, self()})

      receive do
        :resume_projection -> :ok
      after
        5_000 -> :ok
      end
    end
  end

  test "a branch disabled during a section request cannot return its cached representation", %{
    conn: conn
  } do
    branch = insert(:branch, is_active: true)
    other = insert(:branch, is_active: true)
    refresh_worker()

    path = "/client/storefront/v1/sections/stories?branch_id=#{branch.id}"
    assert [tag] = conn |> get(path) |> get_resp_header("etag")
    Cachex.clear(:storefront_cache)

    handler = {__MODULE__, self(), :branch_read}
    read_once = :atomics.new(1, [])
    on_exit(fn -> :telemetry.detach(handler) end)

    :ok =
      :telemetry.attach(
        handler,
        [:delivest, :repo, :query],
        &__MODULE__.pause_branch_read/4,
        {self(), read_once}
      )

    task =
      Task.async(fn ->
        conn |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
      end)

    assert_receive {:branch_read, read_process}, 2_000

    try do
      branch |> Ecto.Changeset.change(is_active: false) |> Repo.update!()
      refresh_worker()
    after
      send(read_process, :resume_branch_read)
    end

    response = Task.await(task)
    assert json_response(response, 404)["error"] == "branch_not_found"
    assert get_resp_header(response, "cache-control") == ["no-store"]

    assert conn
           |> recycle()
           |> get(String.replace(path, branch.id, other.id))
           |> json_response(200)
  end

  @doc false
  def pause_branch_read(_event, _measurements, %{query: query}, {owner, read_once}) do
    if (owner == self() or owner in Process.get(:"$callers", [])) and
         String.contains?(query, ~s(FROM "branches" AS)) and
         :atomics.compare_exchange(read_once, 1, 0, 1) == :ok do
      send(owner, {:branch_read, self()})

      receive do
        :resume_branch_read -> :ok
      after
        5_000 -> :ok
      end
    end
  end

  test "global sections retain complete branch fields and support 304", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    Repo.insert!(%Delivest.Identity.Branch.BranchInfo{branch_id: branch.id})
    refresh_worker()
    branches = get(conn, "/client/storefront/v1/sections/branches")
    body = json_response(branches, 200)
    assert_section_contract(body)
    data = body["data"]
    assert Enum.find(data, &(&1["id"] == branch.id))["branch_info"]
    [tag] = get_resp_header(branches, "etag")

    assert branches
           |> recycle()
           |> put_req_header("if-none-match", tag)
           |> get("/client/storefront/v1/sections/branches")
           |> Map.get(:status) == 304

    franchise =
      conn
      |> recycle()
      |> get("/client/storefront/v1/sections/franchise")
      |> json_response(200)

    assert_section_contract(franchise)
  end

  test "warm conditional section request performs no application SQL", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    refresh_worker()
    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    [tag] = conn |> get(path) |> get_resp_header("etag")
    handler = "storefront-section-warm-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:delivest, :repo, :query],
      fn _, _, metadata, owner ->
        if self() == owner and not String.contains?(metadata[:query] || "", "schema_migrations"),
          do: send(owner, :sql_query)
      end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert conn
           |> recycle()
           |> put_req_header("if-none-match", tag)
           |> get(path)
           |> Map.get(:status) == 304

    refute_received :sql_query
  end

  test "temporal stop expiry changes the menu validator and content", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert(:product, category_id: category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    until = DateTime.utc_now() |> DateTime.add(3, :second) |> DateTime.truncate(:second)

    Repo.insert!(%Delivest.Net.ProductStop{
      branch_id: branch.id,
      product_id: product.id,
      source: "manual",
      until: until
    })

    refresh_worker()
    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    first = get(conn, path)
    [tag] = get_resp_header(first, "etag")
    assert stopped?(json_response(first, 200)["data"], product.id)

    [{:snapshot, revisions, boundaries, epoch, _checked_at}] =
      :ets.lookup(:storefront_revisions_snapshot, :snapshot)

    wait_ms = max(0, DateTime.diff(until, DateTime.utc_now(), :millisecond) + 100)
    Process.send_after(self(), :boundary_elapsed, wait_ms)
    assert_receive :boundary_elapsed, wait_ms + 1_000
    second = first |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert second.status == 200
    [new_tag] = get_resp_header(second, "etag")
    assert new_tag != tag
    refute stopped?(json_response(second, 200)["data"], product.id)

    # A node with the pre-boundary snapshot must calculate the same phase even
    # when its local timer has not run. A fresh post-boundary snapshot agrees.
    :ets.insert(:storefront_revisions_snapshot, {
      :snapshot,
      revisions,
      boundaries,
      epoch,
      System.monotonic_time(:millisecond)
    })

    late = second |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert late.status == 200
    assert get_resp_header(late, "etag") == [new_tag]

    :sys.replace_state(Delivest.Storefront.Revisions, fn state ->
      Enum.each(state.boundaries, fn {_key, {_time, ref}} -> Process.cancel_timer(ref) end)
      %{state | boundaries: %{}, temporal: %{}, phases: %{}}
    end)

    refresh_worker()
    Cachex.clear(:storefront_cache)
    cold = late |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert cold.status == 200
    assert get_resp_header(cold, "etag") == [new_tag]

    assert cold
           |> recycle()
           |> put_req_header("if-none-match", new_tag)
           |> get(path)
           |> Map.get(:status) == 304

    revision_before_duplicate = Delivest.Storefront.Revisions.current("menu", branch.id)

    send(Delivest.Storefront.Revisions, {
      :boundary_reached,
      "menu",
      branch.id,
      DateTime.to_unix(until, :millisecond)
    })

    :sys.get_state(Delivest.Storefront.Revisions)
    assert Delivest.Storefront.Revisions.current("menu", branch.id) == revision_before_duplicate
  end

  test "promotion start and end produce stable menu validators", %{conn: conn} do
    branch = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert(:product, category_id: category.id, slug: "promo-temporal")
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    start_at = DateTime.utc_now() |> DateTime.add(3, :second) |> DateTime.truncate(:second)
    end_at = DateTime.add(start_at, 2, :second)

    insert(:promotion,
      branch_id: branch.id,
      starts_at: start_at,
      ends_at: end_at,
      rules: ~s(then price "promo-temporal" 50)
    )

    refresh_worker()

    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    first = get(conn, path)
    [before_tag] = get_resp_header(first, "etag")
    before_price = menu_price(json_response(first, 200)["data"], product.id)

    await_boundary(start_at)
    started = first |> recycle() |> put_req_header("if-none-match", before_tag) |> get(path)
    assert started.status == 200
    [active_tag] = get_resp_header(started, "etag")
    assert active_tag != before_tag
    active_price = menu_price(json_response(started, 200)["data"], product.id)
    assert active_price < before_price

    await_boundary(end_at)
    ended = started |> recycle() |> put_req_header("if-none-match", active_tag) |> get(path)
    assert ended.status == 200
    [ended_tag] = get_resp_header(ended, "etag")
    assert ended_tag != active_tag
    assert menu_price(json_response(ended, 200)["data"], product.id) == before_price

    refresh_worker()
    Cachex.clear(:storefront_cache)

    assert ended
           |> recycle()
           |> put_req_header("if-none-match", ended_tag)
           |> get(path)
           |> Map.get(:status) == 304
  end

  test "modifier stop expiry restores the menu offer", %{conn: conn} do
    alias Delivest.Net.{Modifier, ModifierGroup, ModifierStop, ProductModifierGroup}

    branch = insert(:branch, is_active: true)
    category = insert(:category)
    product = insert(:product, category_id: category.id)
    group = Repo.insert!(%ModifierGroup{name: "Size", min: 1, max: 1})
    modifier = Repo.insert!(%Modifier{group_id: group.id, name: "Large", price: 500})
    Repo.insert!(%ProductModifierGroup{group_id: group.id, product_id: product.id})
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)
    Delivest.Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    until = DateTime.utc_now() |> DateTime.add(3, :second) |> DateTime.truncate(:second)
    Repo.insert!(%ModifierStop{branch_id: branch.id, modifier_id: modifier.id, until: until})
    refresh_worker()

    path = "/client/storefront/v1/sections/menu?branch_id=#{branch.id}&locale=ru"
    first = get(conn, path)
    [tag] = get_resp_header(first, "etag")
    assert modifier_stopped?(json_response(first, 200)["data"], product.id, modifier.id)

    await_boundary(until)
    second = first |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert second.status == 200
    refute modifier_stopped?(json_response(second, 200)["data"], product.id, modifier.id)
    assert get_resp_header(second, "etag") != [tag]
  end

  test "branch intake pause and load expiry change the branches validator", %{conn: conn} do
    alias Delivest.Identity.Branch.{BranchInfo, IntakeSettings}

    branch = insert(:branch, is_active: true)
    pause_until = DateTime.utc_now() |> DateTime.add(3, :second) |> DateTime.truncate(:second)
    load_until = DateTime.add(pause_until, 2, :second)

    Repo.insert!(%BranchInfo{
      branch_id: branch.id,
      intake: %IntakeSettings{
        paused_until: pause_until,
        load_until: load_until,
        load_minutes: 10
      }
    })

    refresh_worker()
    path = "/client/storefront/v1/sections/branches"
    first = get(conn, path)
    [pause_tag] = get_resp_header(first, "etag")

    await_boundary(pause_until)
    second = first |> recycle() |> put_req_header("if-none-match", pause_tag) |> get(path)
    assert second.status == 200
    [load_tag] = get_resp_header(second, "etag")
    assert load_tag != pause_tag

    await_boundary(load_until)
    third = second |> recycle() |> put_req_header("if-none-match", load_tag) |> get(path)
    assert third.status == 200
    assert get_resp_header(third, "etag") != [load_tag]
  end

  test "rating expiry changes the franchise validator and removes stale rating", %{conn: conn} do
    expires = DateTime.utc_now() |> DateTime.add(3, :second) |> DateTime.truncate(:second)

    Repo.insert!(%Delivest.Franchise.Rating{
      provider: :yandex,
      rating: 4.8,
      reviews_count: 15,
      fetched_at: DateTime.add(expires, -7, :day)
    })

    refresh_worker()
    path = "/client/storefront/v1/sections/franchise"
    first = get(conn, path)
    [tag] = get_resp_header(first, "etag")
    assert json_response(first, 200)["data"]["rating"] != nil

    await_boundary(expires)
    second = first |> recycle() |> put_req_header("if-none-match", tag) |> get(path)
    assert second.status == 200
    assert get_resp_header(second, "etag") != [tag]
    assert json_response(second, 200)["data"]["rating"] == nil
  end

  defp await_boundary(boundary) do
    wait_ms = max(0, DateTime.diff(boundary, DateTime.utc_now(), :millisecond) + 100)
    Process.send_after(self(), :boundary_elapsed, wait_ms)
    assert_receive :boundary_elapsed, wait_ms + 1_000
  end

  defp menu_price(categories, product_id) do
    categories
    |> Enum.flat_map(& &1["products"])
    |> Enum.find(&(&1["id"] == product_id))
    |> Map.fetch!("price")
  end

  defp modifier_stopped?(categories, product_id, modifier_id) do
    categories
    |> Enum.flat_map(& &1["products"])
    |> Enum.find(&(&1["id"] == product_id))
    |> Map.fetch!("modifier_groups")
    |> Enum.flat_map(& &1["modifiers"])
    |> Enum.find(&(&1["id"] == modifier_id))
    |> Map.fetch!("stopped")
  end

  defp stopped?(categories, product_id) do
    Enum.any?(categories, fn category ->
      Enum.any?(category["products"], &(&1["id"] == product_id and &1["stopped"]))
    end)
  end

  defp refresh_worker do
    :ok = Delivest.Storefront.Revisions.sync()
  end

  defp assert_section_contract(body) do
    spec = DelivestWeb.OpenApi.spec()

    schema =
      spec.paths["/client/storefront/v1/sections/{section}"].get.responses[200].content[
        "application/json"
      ].schema

    assert {:ok, _} = OpenApiSpex.cast_value(body, schema, spec)
  end
end
