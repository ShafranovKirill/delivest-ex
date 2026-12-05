import Ecto.Query

alias Delivest.Repo
alias Delivest.Delivery.{Threshold, Zone}
alias Delivest.Franchise.{Documents, LegalDocument}
alias Delivest.Identity.{Branch, Role, Staff}
alias Delivest.Identity.Branch.BranchInfo
alias Delivest.Integrations.Journal
alias Delivest.Integrations.Journal.Request
alias Delivest.Logs.Entry

Logger.configure(level: :warning)

repo_config = Application.fetch_env!(:delivest, Repo)

unless Mix.env() == :dev and repo_config[:database] == "delivest_f01_demo_local" and
         repo_config[:hostname] in ["127.0.0.1", "localhost"] do
  raise "Management fixtures require the local F01 demo database"
end

{:ok, _, _} =
  Ecto.Migrator.with_repo(Repo, fn _repo ->
    center = Repo.get_by!(Branch, slug: "demo-center")
    north = Repo.get_by!(Branch, slug: "demo-north")
    south = Repo.get_by!(Branch, slug: "demo-south")
    _admin = Repo.get_by!(Staff, login: "demo_admin")

    {lat, lng} =
      Repo.one!(
        from info in BranchInfo,
          where: info.branch_id == ^center.id,
          select: {info.latitude, info.longitude}
      )

    true = is_number(lat) and is_number(lng)
    point = {lat, lng}
    timestamp = DateTime.utc_now()

    {:ok, _} =
      Repo.transaction(fn ->
        role =
          Repo.get_by(Role, name: "Менеджер демо-филиала") ||
            %Role{}
            |> Role.changeset(%{
              name: "Менеджер демо-филиала",
              permissions: ~w(branches.read delivery.read integrations.read staff.read)
            })
            |> Repo.insert!()

        for {login, name, branches} <- [
              {"demo_center_manager", "Анна Лебедева", [center]},
              {"demo_north_manager", "Михаил Орлов", [north, south]}
            ] do
          unless Repo.get_by(Staff, login: login) do
            %Staff{}
            |> Staff.changeset(%{
              login: login,
              name: name,
              password: "DemoPassword123!",
              role_id: role.id,
              branches: branches
            })
            |> Repo.insert!()
          end
        end

        for {name, position, radius, color, minutes, thresholds} <- [
              {"Демо · Садовое кольцо", 10, 2.2, "#2563eb", 30,
               [
                 %Threshold{order_from: 60_000, price: 19_000},
                 %Threshold{order_from: 150_000, price: 0}
               ]},
              {"Демо · Третье транспортное кольцо", 11, 5.5, "#7c3aed", 45,
               [
                 %Threshold{order_from: 90_000, price: 29_000},
                 %Threshold{order_from: 220_000, price: 0}
               ]},
              {"Демо · Дальняя зона", 12, 8.0, "#c2410c", 60,
               [%Threshold{order_from: 120_000, price: 39_000}]}
            ] do
          unless Repo.get_by(Zone, branch_id: center.id, name: name) do
            %Zone{
              branch_id: center.id,
              name: name,
              position: position,
              color: color,
              delivery_minutes: minutes
            }
            |> Zone.radius_changeset(point, radius)
            |> Ecto.Changeset.put_embed(:thresholds, thresholds)
            |> Repo.insert!()
          end
        end

        unless Repo.get_by(LegalDocument, kind: :terms) do
          {:ok, _} =
            Documents.save(:terms, """
            Условия использования демонстрационной витрины

            Заказы в этом экземпляре вымышлены. Оплата и фактическая доставка не выполняются.
            """)
        end

        for provider <- ~w(frontpad iiko rkeeper),
            {scenario, status, duration} <- [
              {"catalog", 200, 144},
              {"availability", 503, 381}
            ] do
          url = "https://demo.invalid/fixtures/#{provider}/#{scenario}"

          unless Repo.get_by(Request, branch_id: center.id, provider: provider, url: url) do
            {:ok, _} =
              Journal.record(%{
                provider: provider,
                branch_id: center.id,
                direction: :out,
                method: :get,
                url: url,
                status: status,
                duration_ms: duration,
                response: %{simulated: true, result: scenario}
              })
          end
        end

        for {level, message} <- [
              {"info", "[Демо] Каталог филиала «Центр» подготовлен для сверки"},
              {"warning", "[Демо] Ожидание обновления стоп-листа филиала «Центр»"},
              {"error", "[Демо] Провайдер вернул 503 при проверке доступности"}
            ] do
          unless Repo.get_by(Entry, message: message) do
            Repo.insert!(%Entry{
              level: level,
              message: message,
              source: "local_admin_management_demo",
              metadata: %{"branch" => center.slug, "simulated" => true},
              inserted_at: timestamp
            })
          end
        end
      end)
  end)

IO.puts("Management demo fixtures are ready.")
