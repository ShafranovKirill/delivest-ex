defmodule Delivest.Integrations.YandexEda do
  @behaviour Delivest.Integrations.Channels.Channel

  alias Delivest.{Identity, Repo}
  alias Delivest.Integrations.Channels.Products
  alias Delivest.Integrations.{Health, Journal, StaffAccess}

  alias Delivest.Integrations.YandexEda.{
    BranchSettings,
    BusyMode,
    CourierCode,
    Menu,
    MenuReloadWorker,
    OrderConfirmation,
    OrderEvents,
    OrderIntake,
    OrderLookup,
    OrderRequest,
    OrderStatus,
    Pause,
    Places,
    PushApi,
    Reconciliation,
    Schedule,
    Settings,
    StopList,
    Token,
    Zones
  }

  @menu_delay 10

  @impl true
  def key, do: :yandex_eda

  @impl true
  def name, do: "Яндекс Еда"

  @impl true
  def settings_schema, do: BranchSettings

  @impl true
  def configured?(%BranchSettings{enabled: enabled}),
    do: enabled and StaffAccess.allowed?(:yandex_eda)

  def configured?(_settings), do: false

  @impl true
  def stops_changed(branch_id), do: reload_menu(branch_id, "menu_stop_list")

  @impl true
  def menu_changed(branch_id), do: reload_menu(branch_id, "menu", schedule_in: @menu_delay)

  @impl true
  def health_check(%Settings{} = settings) do
    if PushApi.configured?(settings), do: PushApi.check(settings), else: {:error, :not_configured}
  end

  def get_branch_settings(branch_id) do
    case Identity.get_branch(branch_id, preload: [:info]) do
      {:ok, branch} -> Places.settings(branch) || %BranchSettings{}
      _error -> %BranchSettings{}
    end
  end

  def change_branch_settings(%BranchSettings{} = settings, attrs \\ %{}),
    do: BranchSettings.changeset(settings, attrs)

  def update_branch_settings(staff, branch_id, attrs) do
    with {:ok, branch} <- Identity.get_branch(branch_id, preload: [:info]),
         {:ok, updated} <-
           Identity.update_integrations(staff, branch, %{"channels" => %{"yandex_eda" => attrs}}) do
      previous = Places.settings(branch) || %BranchSettings{}
      current = Places.settings(updated) || %BranchSettings{}
      if previous.generation != current.generation, do: cancel_menu_reload(branch_id)
      menu_changed(updated.id)
      {:ok, current}
    else
      {:error, :info, changeset} -> {:error, nested_changeset(changeset)}
      {:error, _step, changeset} -> {:error, changeset}
      error -> error
    end
  end

  defp cancel_menu_reload(branch_id) do
    import Ecto.Query

    from(j in Oban.Job,
      where: j.worker == ^Oban.Worker.to_string(MenuReloadWorker),
      where: j.state in ["available", "scheduled", "retryable"],
      where: fragment("?->>'branch_id' = ?", j.args, ^branch_id)
    )
    |> Oban.cancel_all_jobs()
  end

  defp nested_changeset(changeset) do
    changeset
    |> Ecto.Changeset.get_change(:channels)
    |> Ecto.Changeset.get_change(:yandex_eda)
  end

  def menu(branch_id) do
    with {:ok, branch} <- Identity.get_branch(branch_id, preload: [:info]),
         do: {:ok, Menu.catalog(branch, get_branch_settings(branch_id))}
  end

  def update_product(staff, product_id, attrs) do
    with {:ok, channel_product} <- Products.update(staff, key(), product_id, attrs) do
      Enum.each(Places.list(), &menu_changed(&1.id))
      {:ok, channel_product}
    end
  end

  def get_settings, do: Repo.one(Settings) || %Settings{}

  def push_available?,
    do: StaffAccess.allowed?(:yandex_eda) and PushApi.configured?(get_settings())

  def enabled_branch_ids do
    if StaffAccess.allowed?(:yandex_eda),
      do: for(branch <- Places.list(), Places.settings(branch).enabled, do: branch.id),
      else: []
  end

  def busy_mode(branch_id), do: BusyMode.active(branch_id)

  def pauses(branch_id), do: with_push(branch_id, &Pause.list(&1, branch_id))

  def pause(staff, branch_id, minutes, tag) do
    if Identity.authorize(staff, "stops.update", branch_id) == :ok,
      do: with_push(branch_id, &Pause.start(&1, branch_id, minutes, tag)),
      else: {:error, :forbidden}
  end

  def resume(staff, branch_id, block_ids) do
    if Identity.authorize(staff, "stops.update", branch_id) == :ok,
      do: with_push(branch_id, &Pause.stop(&1, branch_id, block_ids)),
      else: {:error, :forbidden}
  end

  def reconcile(staff, branch_id, date) do
    if Identity.authorize(staff, "orders.read", branch_id) == :ok,
      do: with_push(branch_id, &Reconciliation.run(&1, branch_id, date)),
      else: {:error, :forbidden}
  end

  def validate_courier_code(staff, branch_id, order_id, code),
    do: with_push(branch_id, &CourierCode.validate(&1, staff, branch_id, order_id, code))

  defp with_push(branch_id, fun) do
    settings = get_settings()

    if StaffAccess.allowed?(:yandex_eda) and PushApi.configured?(settings),
      do: Journal.scope([branch_id: branch_id], fn -> fun.(settings) end),
      else: {:error, :push_not_configured}
  end

  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  def update_settings(staff, attrs) do
    if Identity.can?(staff, "admin") do
      previous = get_settings()

      case previous |> Settings.changeset(attrs) |> Repo.insert_or_update() do
        {:ok, settings} = result ->
          Health.invalidate_on_change(
            :yandex_eda,
            nil,
            previous,
            settings,
            [:client_id, :client_secret, :push_client_id, :push_client_secret]
          )

          result

        other ->
          other
      end
    else
      {:error, :forbidden}
    end
  end

  def rotate_credentials(staff) do
    if Identity.can?(staff, "admin") do
      case get_settings() |> Settings.changeset(%{}) |> Repo.insert_or_update() |> rotate() do
        {:ok, _settings} = result ->
          Health.invalidate(:yandex_eda, nil)
          result

        other ->
          other
      end
    else
      {:error, :forbidden}
    end
  end

  def issue_token(client_id, client_secret) do
    settings = get_settings()

    if StaffAccess.allowed?(:yandex_eda) and Settings.credentials?(settings) and
         Plug.Crypto.secure_compare(settings.client_id, to_string(client_id)) and
         Plug.Crypto.secure_compare(settings.client_secret, to_string(client_secret)),
       do: {:ok, Token.issue(settings)},
       else: {:error, :invalid_client}
  end

  def valid_token?(token),
    do: StaffAccess.allowed?(:yandex_eda) and Token.valid?(get_settings(), token)

  def restaurants, do: Enum.map(Places.list(), &Places.view/1)

  def restaurants_availability, do: Enum.map(Places.list(), &Places.availability/1)

  def composition(restaurant_id) do
    with {:ok, branch, settings} <- Places.fetch(restaurant_id),
         do: {:ok, Menu.composition(branch, settings)}
  end

  def availability(restaurant_id) do
    with {:ok, branch, settings} <- Places.fetch(restaurant_id),
         do: {:ok, StopList.availability(branch, settings)}
  end

  def schedule(restaurant_id) do
    with {:ok, branch, _settings} <- Places.fetch(restaurant_id),
         do: {:ok, Schedule.build(branch.info.working_hours)}
  end

  def zones(restaurant_id) do
    with {:ok, branch, _settings} <- Places.fetch(restaurant_id), do: {:ok, Zones.list(branch)}
  end

  def zone_metas(restaurant_id) do
    with {:ok, branch, _settings} <- Places.fetch(restaurant_id), do: {:ok, Zones.metas(branch)}
  end

  def create_order(params) do
    with {:ok, request} <- OrderRequest.parse(params), do: OrderIntake.create(request)
  end

  def get_order(order_id), do: OrderLookup.fetch(order_id)

  def order_status(order_id) do
    with {:ok, order} <- OrderLookup.fetch(order_id), do: {:ok, OrderStatus.report(order)}
  end

  def cancel_order(order_id, comment) do
    with {:ok, order} <- OrderLookup.fetch(order_id), do: OrderEvents.cancel(order, comment)
  end

  def update_order_status(order_id, params) do
    with {:ok, order} <- OrderLookup.fetch(order_id), do: OrderEvents.status(order, params)
  end

  def update_courier(order_id, params) do
    with {:ok, order} <- OrderLookup.fetch(order_id), do: OrderEvents.courier(order, params)
  end

  def save_feedback(%{"feedback" => %{"rating" => rating} = feedback})
      when rating in 1..5 do
    with {:ok, order} <- feedback_order(feedback), do: OrderEvents.feedback(order, feedback)
  end

  def save_feedback(_params), do: {:error, "feedback.rating must be from 1 to 5"}

  defp feedback_order(feedback) do
    with {:error, :order_not_found} <- OrderLookup.fetch(feedback["orderId"]) do
      case OrderLookup.by_eats_id(feedback["eatsId"]) do
        nil -> {:error, :order_not_found}
        order -> {:ok, order}
      end
    end
  end

  def overdue_orders(branch_id), do: OrderConfirmation.overdue(branch_id)

  def keep_unconfirmed(staff, branch_id, order_id),
    do: OrderConfirmation.keep(staff, branch_id, order_id)

  def confirm_unconfirmed(staff, branch_id, order_id),
    do: OrderConfirmation.accept(staff, branch_id, order_id)

  def cancel_unconfirmed(staff, branch_id, order_id),
    do: OrderConfirmation.cancel(staff, branch_id, order_id)

  def base_url, do: Delivest.Integrations.Assembly.public_url() <> "/integrations/yandex-eda"

  defp reload_menu(branch_id, operation, opts \\ []) do
    if StaffAccess.allowed?(:yandex_eda) and get_branch_settings(branch_id).enabled,
      do:
        %{
          "branch_id" => branch_id,
          "operation" => operation,
          "generation" => get_branch_settings(branch_id).generation
        }
        |> MenuReloadWorker.new(opts)
        |> Oban.insert()

    :ok
  end

  defp rotate({:ok, settings}), do: settings |> Settings.rotate() |> Repo.update()
  defp rotate(error), do: error
end
