alias Delivest.{Features, Relations, Repo}
alias Delivest.Identity.{Branch, RolePresets, Role, Staff, Staffs}
alias Delivest.Identity.Branch.BranchInfo
alias Delivest.Net.{Category, Modifier, ModifierGroup, Product, ProductModifierGroup}
alias Delivest.Oms.{Carts, Order, Orders}
alias Delivest.Integrations.Zvonok

import Ecto.Query

password = "E2ePassword123!"

# Equal endpoints mean a full day, so delivery estimates can cross midnight.
hours =
  Map.new(
    ~w(monday tuesday wednesday thursday friday saturday sunday),
    &{&1, %{"open" => "00:00", "close" => "00:00", "enabled" => true}}
  )

RolePresets.seed()

# The dev-only phone confirmation shortcut lets browser tests sign in as distinct
# clients without contacting an external calling provider.
unless Repo.one(Zvonok.Settings) do
  %Zvonok.Settings{}
  |> Zvonok.Settings.changeset(%{
    public_key: "e2e-public-key",
    campaign_id: "e2e-campaign",
    webhook_token: "e2e-webhook-token",
    enabled: true,
    dev_skip_calls: true
  })
  |> Repo.insert!()
end

branch =
  Repo.get_by(Branch, slug: "e2e") ||
    %Branch{}
    |> Branch.changeset(%{name: "E2E", slug: "e2e", code: "E2E", is_active: true})
    |> Repo.insert!()

for feature <- [
      "analytics_funnel",
      "analytics_links",
      "analytics_extended",
      "analytics_franchise"
    ],
    scope <- [:franchise, {:branch, branch.id}] do
  {:ok, _} = Features.configure(feature, scope, true, actor: "e2e-seed")
end

{:ok, _} = Features.configure("couriers", :franchise, true, actor: "e2e-seed")
{:ok, _} = Features.configure("couriers", {:branch, branch.id}, true, actor: "e2e-seed")

Repo.get_by(BranchInfo, branch_id: branch.id) ||
  %BranchInfo{
    board_token: "e2e-board",
    fiscal: %Delivest.Fiscal.BranchSettings{
      mode: :own,
      inn: "5544332219",
      payment_address: "https://v5.online.atol.ru",
      email: "e2e@example.com",
      atol: %Delivest.Integrations.AtolOnline.Settings{
        login: "e2e",
        password: "e2e",
        group_code: "e2e-group",
        callback_token: "e2e"
      }
    }
  }
  |> BranchInfo.changeset(%{
    branch_id: branch.id,
    address: "Москва, Тверская улица, 7",
    city: "Москва",
    latitude: 55.757718,
    longitude: 37.611347,
    phone_number: "+74951234567",
    delivery_time: 45,
    working_hours: hours,
    # Flow scenarios use the nearest checkout slot, including across midnight;
    # dedicated scheduling tests cover delayed kitchen sends.
    kitchen: %{enabled: true, lead_minutes: 1440},
    couriers: %{source: :staff, search: :preparing}
  })
  |> Repo.insert!()

# POS scenarios need fiscal receipts even when the global gate defaults to off.
{:ok, _} = Delivest.Franchise.SettingsStore.save(%{fiscal_enabled: true})

role = fn name -> Repo.one!(from r in Role, where: r.name == ^name) end

for {login, name, role_name} <- [
      {"e2e_admin", "Админ", "Администратор"},
      {"e2e_operator", "Оператор", "Оператор"},
      {"e2e_kitchen", "Кухня", "Кухня"},
      {"e2e_courier", "Курьер", "Курьер"},
      {"e2e_cashier", "Кассир", "Кассир"}
    ],
    is_nil(Repo.get_by(Staff, login: login)) do
  {:ok, _staff} =
    Staffs.system_create_staff(%{
      login: login,
      name: name,
      password: password,
      password_confirmation: password,
      role_id: role.(role_name).id,
      branch_ids: [branch.id]
    })
end

category_ids = Relations.list_target_ids("Branch", branch.id, "Category")

unless Repo.exists?(from c in Category, where: c.id in ^category_ids) do
  Repo.transaction(fn ->
    category =
      %Category{}
      |> Category.changeset(%{name: "Пицца", order: 1.0, is_active: true})
      |> Repo.insert!()

    {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Category", category.id)

    for {name, price, order} <- [{"Маргарита", 59_000, 1.0}, {"Пепперони", 69_000, 2.0}] do
      product =
        %Product{order: order}
        |> Product.changeset(%{
          name: name,
          price: price,
          weight: 450,
          category_id: category.id,
          slug: "e2e-#{order |> trunc()}",
          is_active: true
        })
        |> Repo.insert!()

      {:ok, _} = Relations.create_relation(Repo, "Branch", branch.id, "Product", product.id)
    end
  end)
end

# Opt-in isolated media fixture for the report-only storefront performance workflow.
# The workflow copies deterministic images into priv/static/images and serves them
# through Phoenix Plug.Static; no S3 service or external image host is involved.
if System.get_env("MENU_PERFORMANCE_PHOTO_FIXTURE") == "1" do
  alias Delivest.Media.File, as: MediaFile

  product = Repo.get_by!(Product, slug: "e2e-1")

  variants =
    for width <- [192, 384, 800], into: %{} do
      {Integer.to_string(width), %{"key" => "menu-performance-#{width}.webp", "width" => width}}
    end

  media =
    Repo.get_by(MediaFile, bucket: "images", key: "menu-performance.png") ||
      %MediaFile{
        bucket: "images",
        key: "menu-performance.png",
        original_name: "menu-performance.png",
        mime_type: "image/png",
        size: 13_708,
        is_private: false,
        context: :product,
        owner_id: product.id
      }
      |> Repo.insert!()

  media
  |> Ecto.Changeset.change(thumb_key: "menu-performance-800.webp", variant_keys: variants)
  |> Repo.update!()

  product
  |> Ecto.Changeset.change(media_id: media.id)
  |> Repo.update!()
end

# A separate, inactive branch with enough orders to exercise the pickup board paging.
# It stays inactive so it does not appear in the customer branch picker.
board_branch =
  Repo.get_by(Branch, slug: "e2e-board") ||
    %Branch{}
    |> Branch.changeset(%{name: "E2E Board", slug: "e2e-board", code: "E2EB", is_active: false})
    |> Repo.insert!()

if board_branch.is_active do
  board_branch |> Ecto.Changeset.change(is_active: false) |> Repo.update!()
end

unless Repo.get_by(BranchInfo, branch_id: board_branch.id) do
  Repo.insert!(%BranchInfo{branch_id: board_branch.id, board_token: "e2e-board-many"})
end

category = Repo.get_by!(Category, name: "Пицца")
product = Repo.get_by!(Product, slug: "e2e-1")
modifier_product = Repo.get_by!(Product, slug: "e2e-2")

# Keep the price-button path covered when a product has a required default modifier.
group =
  Repo.get_by(ModifierGroup, name: "E2E Тесто") ||
    Repo.insert!(%ModifierGroup{name: "E2E Тесто", min: 1, max: 1})

Repo.get_by(Modifier, group_id: group.id, name: "Классическое") ||
  Repo.insert!(%Modifier{
    group_id: group.id,
    name: "Классическое",
    price: 0,
    is_default: true
  })

if previous_group = Repo.get_by(ProductModifierGroup, product_id: product.id, group_id: group.id) do
  Repo.delete!(previous_group)
end

Repo.get_by(ProductModifierGroup, product_id: modifier_product.id, group_id: group.id) ||
  Repo.insert!(%ProductModifierGroup{product_id: modifier_product.id, group_id: group.id})

unless Relations.related?("Branch", board_branch.id, "Product", product.id) do
  {:ok, _} =
    Relations.create_relation(Repo, "Branch", board_branch.id, "Product", product.id)
end

order_count = 40

existing_orders =
  Repo.aggregate(from(o in Order, where: o.branch_id == ^board_branch.id), :count)

if existing_orders < order_count do
  for index <- (existing_orders + 1)..order_count//1 do
    {:ok, cart} =
      Carts.create_cart(%{session_id: "e2e-board-#{index}", branch_id: board_branch.id})

    {:ok, _, _} = Carts.add_item(cart.id, product.id, 1)

    {:ok, order} =
      Orders.create_order(%{
        "cart_id" => cart.id,
        "branch_id" => board_branch.id,
        "fulfillment_type" => "pickup",
        "payment_method" => "cash"
      })

    status = if rem(index, 2) == 0, do: :preparing, else: :ready

    order
    |> Ecto.Changeset.change(status: status)
    |> Repo.update!()
  end
end

# Isolated staff catalog for browser pagination checks. Inactive branches stay
# out of the customer branch picker and do not change the /e2e menu fixture.
pagination_branch =
  Repo.get_by(Branch, slug: "e2e-pagination") ||
    %Branch{}
    |> Branch.changeset(%{
      name: "E2E Pagination",
      slug: "e2e-pagination",
      code: "E2EP",
      is_active: false
    })
    |> Repo.insert!()

other_pagination_branch =
  Repo.get_by(Branch, slug: "e2e-pagination-other") ||
    %Branch{}
    |> Branch.changeset(%{
      name: "E2E Pagination Other",
      slug: "e2e-pagination-other",
      code: "E2EO",
      is_active: false
    })
    |> Repo.insert!()

for test_branch <- [pagination_branch, other_pagination_branch] do
  Repo.get_by(BranchInfo, branch_id: test_branch.id) ||
    Repo.insert!(%BranchInfo{branch_id: test_branch.id})
end

unless Repo.get_by(Staff, login: "e2e_pagination") do
  {:ok, _staff} =
    Staffs.system_create_staff(%{
      login: "e2e_pagination",
      name: "Пагинация",
      password: password,
      password_confirmation: password,
      role_id: role.("Оператор").id,
      branch_ids: [pagination_branch.id]
    })
end

pagination_categories =
  for {name, order} <- [{"E2E Pagination A", 1.0}, {"E2E Pagination B", 2.0}] do
    category =
      Repo.get_by(Category, name: name) ||
        %Category{}
        |> Category.changeset(%{name: name, order: order, is_active: true})
        |> Repo.insert!()

    unless Relations.related?("Branch", pagination_branch.id, "Category", category.id) do
      {:ok, _} =
        Relations.create_relation(Repo, "Branch", pagination_branch.id, "Category", category.id)
    end

    category
  end

for index <- 1..21 do
  slug = "e2e-pagination-#{index}"

  product =
    Repo.get_by(Product, slug: slug) ||
      %Product{}
      |> Product.changeset(%{
        name: "Pagination #{String.pad_leading(to_string(index), 2, "0")}",
        price: 10_000,
        slug: slug,
        # Keep one legacy product assigned to another branch's category for isolation checks.
        category_id:
          cond do
            index == 21 -> category.id
            index <= 6 -> hd(pagination_categories).id
            true -> List.last(pagination_categories).id
          end,
        is_active: rem(index, 2) == 1
      })
      |> Repo.insert!()

  unless Relations.related?("Branch", pagination_branch.id, "Product", product.id) do
    {:ok, _} =
      Relations.create_relation(Repo, "Branch", pagination_branch.id, "Product", product.id)
  end
end

other_product =
  Repo.get_by(Product, slug: "e2e-pagination-hidden") ||
    %Product{}
    |> Product.changeset(%{
      name: "Pagination Hidden",
      price: 10_000,
      slug: "e2e-pagination-hidden",
      is_active: true
    })
    |> Repo.insert!()

unless Relations.related?("Branch", other_pagination_branch.id, "Product", other_product.id) do
  {:ok, _} =
    Relations.create_relation(
      Repo,
      "Branch",
      other_pagination_branch.id,
      "Product",
      other_product.id
    )
end

IO.puts("E2E data is ready")

Code.require_file("e2e_analytics_seeds.exs", __DIR__)
