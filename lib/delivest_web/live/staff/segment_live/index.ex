defmodule DelivestWeb.Staff.SegmentLive.Index do
  use DelivestWeb, :live_view

  alias Delivest.{Features, Identity, Segments}

  @poll_duration 1_800_000

  on_mount {DelivestWeb.Hooks.Permission, "segments.read"}

  @impl true
  def mount(_params, _session, socket) do
    if Segments.available?(socket.assigns.current_staff) do
      branches =
        Enum.filter(
          socket.assigns.staff_branches,
          &Features.enabled?("segments", {:branch, &1.id})
        )

      socket =
        socket
        |> assign(
          page_title: "Сегменты",
          can_manage: Identity.can?(socket.assigns.current_staff, "segments.manage"),
          branches: branches,
          group: nil,
          calculation: nil,
          poll_token: nil,
          poll_until: nil,
          poll_count: 0,
          policy_impact: nil,
          pending_member: nil,
          active_tab: nil,
          client_page: nil,
          client_params: %{},
          client_search_error: nil,
          selected_branches: [],
          conditions: [],
          condition_metric: "order_count",
          condition_error: nil,
          name_error: nil,
          scope_error: nil,
          reviewing: false,
          audience_preview: nil,
          preview_query: nil,
          groups_empty: false,
          after_id: nil,
          last_group_id: nil,
          draft: %{"name" => "", "kind" => "manual", "scope" => "branches", "match" => "all"},
          form:
            to_form(%{"name" => "", "kind" => "manual", "scope" => "branches", "match" => "all"},
              as: :segment
            ),
          condition_form:
            to_form(%{"metric" => "order_count", "op" => "gte", "value" => ""}, as: :condition),
          client_filter_form: to_form(%{"search" => ""}, as: :filter)
        )
        |> attach_hook(:segments_feature_gate, :handle_event, &check_event/3)

      {:ok, socket}
    else
      {:ok, redirect(socket, to: ~p"/staff/branches/select")}
    end
  end

  defp check_event(_event, _params, socket) do
    if Segments.available?(socket.assigns.current_staff) do
      {:cont, socket}
    else
      {:halt, redirect(socket, to: ~p"/staff/branches/select")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    staff = socket.assigns.current_staff

    socket =
      assign(socket, poll_token: make_ref(), poll_until: nil, poll_count: 0, calculation: nil)

    case socket.assigns.live_action do
      :index ->
        case Segments.list_page(staff, after: params["after"]) do
          {:ok, %{entries: groups, next_cursor: next_cursor}} ->
            {:noreply,
             socket
             |> assign(
               group: nil,
               after_id: params["after"],
               last_group_id: next_cursor,
               groups_empty: groups == []
             )
             |> stream(:groups, groups, reset: true)}

          _ ->
            {:noreply, redirect(socket, to: ~p"/staff/branches/select")}
        end

      :new ->
        if socket.assigns.can_manage,
          do:
            {:noreply,
             assign(socket,
               group: nil,
               policy_impact: nil,
               pending_member: nil,
               reviewing: false,
               draft: %{"name" => "", "kind" => "manual", "scope" => "branches", "match" => "all"},
               form:
                 to_form(
                   %{"name" => "", "kind" => "manual", "scope" => "branches", "match" => "all"},
                   as: :segment
                 ),
               selected_branches: [],
               conditions: [],
               condition_metric: "order_count",
               condition_error: nil,
               name_error: nil,
               scope_error: nil,
               condition_form:
                 to_form(%{"metric" => "order_count", "op" => "gte", "value" => ""},
                   as: :condition
                 ),
               client_page: nil
             )},
          else: {:noreply, push_navigate(socket, to: ~p"/staff/segments")}

      :edit ->
        if socket.assigns.can_manage do
          case Segments.get(staff, params["id"]) do
            {:ok, group} ->
              draft = %{
                "name" => group.name,
                "kind" => Atom.to_string(group.kind),
                "scope" => Atom.to_string(group.scope),
                "match" => (group.rules && group.rules["match"]) || "all"
              }

              {:noreply,
               socket
               |> assign(
                 group: group,
                 policy_impact: nil,
                 pending_member: nil,
                 reviewing: false,
                 draft: draft,
                 selected_branches: Enum.map(group.branches, & &1.id),
                 conditions: (group.rules && group.rules["conditions"]) || [],
                 condition_error: nil,
                 name_error: nil,
                 scope_error: nil,
                 condition_metric: "order_count",
                 condition_form:
                   to_form(%{"metric" => "order_count", "op" => "gte", "value" => ""},
                     as: :condition
                   ),
                 form: to_form(draft, as: :segment),
                 client_page: nil
               )
               |> refresh_preview()}

            _ ->
              {:noreply, push_navigate(socket, to: ~p"/staff/segments")}
          end
        else
          {:noreply, push_navigate(socket, to: ~p"/staff/segments")}
        end

      :show ->
        case Segments.get(staff, params["id"]) do
          {:ok, group} ->
            socket =
              socket
              |> assign(group: group, calculation: segment_status(staff, group))
              |> poll_segment()

            tab = if params["tab"] in ["clients", "settings"], do: params["tab"]

            if tab == "clients" do
              client_params =
                params
                |> Map.take(~w(page search sort direction mode))
                |> Map.put_new("mode", "members")

              case Segments.paginated_clients(staff, group.id, client_params) do
                {:ok, page} ->
                  {:noreply,
                   assign(socket,
                     group: group,
                     active_tab: tab,
                     after_id: params["after"] || socket.assigns.after_id,
                     client_page: page,
                     client_params: client_page_params(page),
                     client_filter_form: to_form(%{"search" => page.search}, as: :filter),
                     client_search_error: nil,
                     pending_member: nil,
                     policy_impact: nil
                   )}

                _ ->
                  {:noreply,
                   socket
                   |> put_flash(
                     :error,
                     "Не удалось открыть список с этими параметрами. Поиск сброшен."
                   )
                   |> push_patch(to: ~p"/staff/segments/#{group.id}?tab=clients")}
              end
            else
              {:noreply,
               assign(socket,
                 group: group,
                 active_tab: tab,
                 after_id: params["after"] || socket.assigns.after_id,
                 client_page: nil,
                 client_params: %{},
                 pending_member: nil,
                 policy_impact: nil
               )}
            end

          _ ->
            {:noreply, push_navigate(socket, to: ~p"/staff/segments")}
        end
    end
  end

  defp segment_status(staff, %{kind: :dynamic, id: id}) do
    case Segments.calculation_status(staff, id) do
      {:ok, status} -> status
      _ -> nil
    end
  end

  defp segment_status(_, _), do: nil

  defp poll_segment(socket) do
    if connected?(socket) && socket.assigns.calculation &&
         socket.assigns.calculation.state in [:queued, :running] do
      until_at = socket.assigns.poll_until || System.monotonic_time(:millisecond) + @poll_duration

      Process.send_after(
        self(),
        {:segment_poll, socket.assigns.poll_token, socket.assigns.group.id},
        if(socket.assigns.poll_count < 10, do: 1_500, else: 5_000)
      )

      assign(socket, poll_until: until_at, poll_count: socket.assigns.poll_count + 1)
    else
      socket
    end
  end

  @impl true
  def handle_info({:segment_poll, token, id}, socket) do
    if token == socket.assigns.poll_token && socket.assigns.live_action == :show &&
         socket.assigns.group && socket.assigns.group.id == id &&
         socket.assigns.poll_until &&
         System.monotonic_time(:millisecond) < socket.assigns.poll_until &&
         socket.assigns.calculation && socket.assigns.calculation.state in [:queued, :running] do
      case Segments.calculation_status(socket.assigns.current_staff, id) do
        {:ok, status} ->
          socket = assign(socket, calculation: status)

          socket =
            if status.state in [:ready, :error] do
              case Segments.get(socket.assigns.current_staff, id) do
                {:ok, group} ->
                  socket = assign(socket, group: group)

                  if socket.assigns.active_tab == "clients" && socket.assigns.client_page do
                    case Segments.paginated_clients(
                           socket.assigns.current_staff,
                           id,
                           socket.assigns.client_params
                         ) do
                      {:ok, page} ->
                        assign(socket, client_page: page, client_params: client_page_params(page))

                      _ ->
                        socket
                    end
                  else
                    socket
                  end

                _ ->
                  socket
              end
            else
              socket
            end

          {:noreply, poll_segment(socket)}

        _ ->
          {:noreply, assign(socket, calculation: nil)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "recalculate_segment",
        _,
        %{assigns: %{live_action: :show, can_manage: true, group: %{kind: :dynamic} = group}} =
          socket
      ) do
    case Segments.recalculate_now(Identity.fresh_staff(socket.assigns.current_staff), group.id) do
      {:ok, status} ->
        {:noreply,
         socket
         |> assign(calculation: status, poll_until: nil, poll_count: 0, poll_token: make_ref())
         |> poll_segment()}

      _ ->
        {:noreply, put_flash(socket, :error, "Не удалось запустить пересчёт сегмента")}
    end
  end

  def handle_event("recalculate_segment", _, socket), do: {:noreply, socket}

  def handle_event(
        "recalculate_list_segment",
        %{"id" => id},
        %{assigns: %{live_action: :index, can_manage: true}} = socket
      ) do
    case Segments.recalculate_now(Identity.fresh_staff(socket.assigns.current_staff), id) do
      {:ok, _} -> {:noreply, put_flash(socket, :info, "Пересчёт поставлен в очередь")}
      _ -> {:noreply, put_flash(socket, :error, "Не удалось запустить пересчёт сегмента")}
    end
  end

  def handle_event("recalculate_list_segment", _, socket), do: {:noreply, socket}

  @impl true
  def handle_event("change_settings", params, socket) do
    {:noreply, socket |> update_settings(params) |> refresh_preview()}
  end

  def handle_event("toggle_branch", %{"id" => id}, socket) do
    if socket.assigns.live_action == :new and
         Enum.any?(socket.assigns.branches, &(&1.id == id)) do
      selected = socket.assigns.selected_branches
      selected = if id in selected, do: List.delete(selected, id), else: [id | selected]

      {:noreply,
       socket |> assign(selected_branches: selected, scope_error: nil) |> refresh_preview()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_condition", _, socket) do
    if socket.assigns.draft["kind"] == "dynamic" do
      case append_condition(socket, socket.assigns.condition_form.params) do
        {:ok, socket} -> {:noreply, refresh_preview(socket)}
        {:error, message} -> {:noreply, assign(socket, condition_error: message)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_condition", %{"index" => index}, socket) do
    case Integer.parse(index) do
      {number, ""} when number >= 0 and number < length(socket.assigns.conditions) ->
        {:noreply,
         socket
         |> assign(conditions: List.delete_at(socket.assigns.conditions, number))
         |> refresh_preview()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("submit_settings", params, socket) do
    socket = update_settings(socket, params)

    cond do
      String.trim(socket.assigns.draft["name"] || "") == "" ->
        {:noreply, assign(socket, name_error: "Введите название сегмента.")}

      socket.assigns.live_action == :new and socket.assigns.draft["scope"] == "branches" and
          socket.assigns.selected_branches == [] ->
        {:noreply, assign(socket, scope_error: "Выберите хотя бы один филиал.")}

      true ->
        review_conditions(socket)
    end
  end

  def handle_event("back", _, socket), do: {:noreply, assign(socket, reviewing: false)}

  def handle_event("client_search", %{"filter" => %{"search" => search}}, socket) do
    if String.length(search) > 100 do
      {:noreply, assign(socket, client_search_error: "Поиск: не больше 100 символов.")}
    else
      {:noreply, patch_clients(socket, %{"search" => search, "page" => "1"})}
    end
  end

  def handle_event("client_page", %{"page" => page}, socket) do
    {:noreply, patch_clients(socket, %{"page" => page})}
  end

  def handle_event("save", _, socket) do
    if socket.assigns.can_manage do
      attrs = socket.assigns.draft |> Map.take(~w(name kind scope))

      attrs =
        if attrs["kind"] == "dynamic", do: Map.put(attrs, "rules", rules(socket)), else: attrs

      result =
        if socket.assigns.live_action == :edit do
          updates = Map.take(attrs, ~w(name rules))

          Segments.update(
            Identity.fresh_staff(socket.assigns.current_staff),
            socket.assigns.group.id,
            updates
            |> Map.put("expected_revision", socket.assigns.group.revision)
            |> Map.put(
              "policy_confirmation",
              socket.assigns.policy_impact && socket.assigns.policy_impact.fingerprint
            )
          )
        else
          Segments.create(
            Identity.fresh_staff(socket.assigns.current_staff),
            attrs,
            socket.assigns.selected_branches
          )
        end

      case result do
        {:ok, group} ->
          socket =
            if socket.assigns.live_action == :new and group.kind == :manual,
              do:
                put_flash(
                  socket,
                  :info,
                  "Сегмент создан. Добавьте клиентов во вкладке «Клиенты»."
                ),
              else: socket

          {:noreply, push_navigate(socket, to: ~p"/staff/segments/#{group.id}")}

        {:error, :stale} ->
          {:noreply,
           put_flash(socket, :error, "Сегмент изменился. Откройте его заново перед сохранением")}

        {:error, {:policy_confirmation_required, impact}} ->
          {:noreply, assign(socket, policy_impact: impact)}

        _ ->
          {:noreply, put_flash(socket, :error, "Не удалось сохранить сегмент")}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_member", %{"id" => id}, socket) do
    mutate_member(socket, :add, id)
  end

  def handle_event("remove_member", %{"id" => id}, socket) do
    mutate_member(socket, :remove, id)
  end

  def handle_event("confirm_member", _, socket) do
    case socket.assigns.pending_member do
      {action, id, revision, fingerprint} ->
        mutate_member(socket, action, id, %{
          expected_revision: revision,
          policy_confirmation: fingerprint
        })

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel_member", _, socket),
    do: {:noreply, assign(socket, pending_member: nil, policy_impact: nil)}

  defp mutate_member(socket, action, id, opts \\ %{}) do
    result =
      case action do
        :add ->
          Segments.add_member(
            Identity.fresh_staff(socket.assigns.current_staff),
            socket.assigns.group.id,
            id,
            opts
          )

        :remove ->
          Segments.remove_member(
            Identity.fresh_staff(socket.assigns.current_staff),
            socket.assigns.group.id,
            id,
            opts
          )
      end

    case result do
      :ok ->
        {:ok, group} = Segments.get(socket.assigns.current_staff, socket.assigns.group.id)

        {:ok, page} =
          Segments.paginated_clients(
            socket.assigns.current_staff,
            group.id,
            socket.assigns.client_params
          )

        requested_page = socket.assigns.client_params["page"]

        socket =
          assign(socket,
            group: group,
            pending_member: nil,
            policy_impact: nil,
            client_page: page,
            client_params: client_page_params(page)
          )

        {:noreply,
         if to_string(page.page) != to_string(requested_page) do
           patch_clients(socket, %{"page" => to_string(page.page)})
         else
           socket
         end}

      {:error, {:policy_confirmation_required, impact}} ->
        {:noreply,
         assign(socket,
           policy_impact: impact,
           pending_member: {action, id, socket.assigns.group.revision, impact.fingerprint}
         )}

      {:error, :stale} ->
        {:noreply, put_flash(socket, :error, "Сегмент изменился. Откройте его заново")}

      _ ->
        {:noreply, put_flash(socket, :error, "Не удалось изменить участника")}
    end
  end

  defp rules(socket),
    do: %{
      "version" => 1,
      "match" => socket.assigns.draft["match"],
      "conditions" => socket.assigns.conditions
    }

  defp update_settings(socket, params) do
    values = Map.get(params, "segment", %{})

    fields =
      if socket.assigns.live_action == :edit, do: ~w(name match), else: ~w(name kind scope match)

    draft = Map.merge(socket.assigns.draft, Map.take(values, fields))
    kind_changed = draft["kind"] != socket.assigns.draft["kind"]

    condition =
      if kind_changed do
        %{"metric" => "order_count", "op" => "gte", "value" => ""}
      else
        Map.merge(socket.assigns.condition_form.params, Map.get(params, "condition", %{}))
      end

    assign(socket,
      draft: draft,
      form: to_form(draft, as: :segment),
      selected_branches:
        if(draft["scope"] == "franchise", do: [], else: socket.assigns.selected_branches),
      conditions: if(kind_changed, do: [], else: socket.assigns.conditions),
      condition_form: to_form(condition, as: :condition),
      condition_metric: condition["metric"],
      condition_error: nil,
      name_error: nil,
      scope_error: nil
    )
  end

  defp client_page_params(page) do
    %{
      "page" => to_string(page.page),
      "search" => page.search,
      "sort" => page.sort,
      "direction" => page.direction,
      "mode" => page.mode
    }
  end

  defp patch_clients(socket, changes) do
    query = client_query(socket.assigns.client_params, changes)

    push_patch(socket, to: ~p"/staff/segments/#{socket.assigns.group.id}?#{query}")
  end

  defp client_query(params, changes),
    do: params |> Map.merge(changes) |> Map.put("tab", "clients")

  defp client_card_query(params, group_id, after_id) do
    query = Map.put(params, "from_segment", group_id)
    if after_id, do: Map.put(query, "after", after_id), else: query
  end

  defp pending_member_label({action, id, _, _}, clients) do
    client = Enum.find(clients, &(&1.id == id))
    verb = if action == :add, do: "Добавить", else: "Убрать"
    name = if client, do: client.name || client.phone, else: "клиента"
    "#{verb} #{name}?"
  end

  defp client_sort_path(group_id, params, page, field) do
    direction =
      if page.sort == field and page.direction == "asc", do: "desc", else: "asc"

    ~p"/staff/segments/#{group_id}?#{client_query(params, %{"sort" => field, "direction" => direction, "page" => "1"})}"
  end

  defp client_sort_label(page, field, label) do
    if page.sort == field do
      direction = if page.direction == "desc", do: "по убыванию", else: "по возрастанию"
      "#{label}, #{direction}"
    else
      label
    end
  end

  defp client_sort_arrow(page) do
    if page.direction == "desc", do: "↓", else: "↑"
  end

  defp client_pager(assigns) do
    ~H"""
    <.pagination_navigation
      current={@page.page}
      total={@page.total_pages}
      event="client_page"
      label="Страницы клиентов"
    />
    """
  end

  defp review_conditions(socket) do
    if socket.assigns.draft["kind"] == "manual" do
      {:noreply, assign(socket, reviewing: true)}
    else
      params = socket.assigns.condition_form.params
      pending = String.trim(to_string(params["value"] || ""))

      result =
        if pending == "" and socket.assigns.conditions != [],
          do: {:ok, socket},
          else: append_condition(socket, params)

      case result do
        {:ok, updated} -> {:noreply, updated |> assign(reviewing: true) |> refresh_preview()}
        {:error, message} -> {:noreply, assign(socket, condition_error: message)}
      end
    end
  end

  defp append_condition(socket, params) do
    with {:ok, condition} <- build_condition(socket, params) do
      candidate = socket.assigns.conditions ++ [condition]

      if match?(
           {:ok, _},
           Segments.Rules.validate(Map.put(rules(socket), "conditions", candidate))
         ) do
        {:ok,
         assign(socket,
           conditions: candidate,
           condition_error: nil,
           condition_form: to_form(Map.put(params, "value", ""), as: :condition)
         )}
      else
        {:error, "Выберите показатель и сравнение для условия."}
      end
    end
  end

  defp build_condition(socket, params) do
    value = String.trim(to_string(params["value"] || ""))
    metric = params["metric"]
    parsed = parse_value(metric, value)

    message =
      cond do
        value == "" ->
          "Укажите значение условия. Например, 1 заказ."

        parsed < 0 ->
          if metric in ["total_spent", "avg_check"],
            do: "Введите неотрицательную сумму в рублях с точностью до копеек.",
            else: "Введите целое неотрицательное число."

        parsed >
            if(metric in ["total_spent", "avg_check"], do: 1_000_000_000_000, else: 1_000_000) ->
          if metric in ["total_spent", "avg_check"],
            do: "Сумма слишком большая. Максимум — 10 000 000 000 ₽.",
            else: "Значение слишком большое. Максимум — 1 000 000."

        length(socket.assigns.conditions) >= 8 ->
          "Можно добавить не больше 8 условий."

        true ->
          nil
      end

    if message do
      {:error, message}
    else
      {:ok, %{"metric" => metric, "op" => params["op"], "value" => parsed}}
    end
  end

  defp refresh_preview(socket) do
    query = preview_query(socket)
    previous_query = socket.assigns.preview_query

    cond do
      !connected?(socket) or query == previous_query ->
        socket

      is_nil(query) ->
        socket
        |> cancel_async(:audience_preview)
        |> assign(audience_preview: nil, preview_query: nil)

      true ->
        {scope, branch_ids, rules} = query
        staff = socket.assigns.current_staff

        socket
        |> cancel_async(:audience_preview)
        |> assign(audience_preview: :loading, preview_query: query)
        |> start_async(:audience_preview, fn ->
          staff
          |> Identity.fresh_staff()
          |> Segments.preview_dynamic(%{"scope" => scope}, branch_ids, rules)
        end)
    end
  end

  defp preview_query(%{assigns: %{live_action: action, draft: %{"kind" => "dynamic"}}} = socket)
       when action in [:new, :edit] do
    %{draft: draft, selected_branches: ids, condition_form: condition_form} = socket.assigns
    rules = rules(socket)

    rules =
      case build_condition(socket, condition_form.params) do
        {:ok, condition} -> Map.update!(rules, "conditions", &(&1 ++ [condition]))
        {:error, _} -> rules
      end

    if (draft["scope"] == "franchise" or ids != []) and
         match?({:ok, _}, Segments.Rules.validate(rules)) do
      {draft["scope"], ids, rules}
    end
  end

  defp preview_query(_), do: nil

  @impl true
  def handle_async(:audience_preview, {:ok, {:ok, preview}}, socket) do
    {:noreply, assign(socket, audience_preview: preview)}
  end

  def handle_async(:audience_preview, _, %{assigns: %{preview_query: nil}} = socket),
    do: {:noreply, socket}

  def handle_async(:audience_preview, _, socket) do
    {:noreply, assign(socket, audience_preview: :error)}
  end

  defp parse_value(metric, text) when metric in ["total_spent", "avg_check"] do
    case Decimal.parse(text) do
      {rubles, ""} ->
        kopecks = Decimal.mult(rubles, 100)

        if Decimal.equal?(kopecks, Decimal.round(kopecks, 0)),
          do: Decimal.to_integer(kopecks),
          else: -1

      _ ->
        -1
    end
  end

  defp parse_value(_metric, text) do
    case Integer.parse(text) do
      {number, ""} -> number
      _ -> -1
    end
  end

  defp metric_label("days_since_last_order"), do: "Полных суток без покупок"
  defp metric_label("order_count"), do: "Количество заказов"
  defp metric_label("total_spent"), do: "Сумма покупок"
  defp metric_label("avg_check"), do: "Средний чек"
  defp metric_label(_), do: "Показатель"

  defp branch_names(branches, selected_ids) do
    branches
    |> Enum.filter(&(&1.id in selected_ids))
    |> Enum.map_join(", ", & &1.name)
  end

  defp segment_refresh_label(%{kind: :manual}), do: "—"
  defp segment_refresh_label(%{last_refreshed_at: nil}), do: "Ещё не рассчитан"

  defp segment_refresh_label(%{last_refreshed_at: at}) do
    Calendar.strftime(Delivest.LocalTime.local(at, nil), "%d.%m.%Y %H:%M") <>
      " (" <> Delivest.LocalTime.timezone(nil) <> ")"
  end

  defp operator_label(op), do: %{"eq" => "равно", "gte" => "не меньше", "lte" => "не больше"}[op]

  defp condition_value(%{"metric" => metric, "value" => value})
       when metric in ["total_spent", "avg_check"],
       do: "#{Decimal.div(value, 100)} ₽"

  defp condition_value(%{"value" => value}), do: value

  attr :id, :string, required: true
  attr :conditions, :list, required: true
  attr :editable, :boolean, default: false

  defp conditions_table(assigns) do
    ~H"""
    <.table
      id={@id}
      rows={Enum.with_index(@conditions)}
      row_id={
        fn {_condition, index} -> if @editable, do: "condition-#{index}", else: "#{@id}-#{index}" end
      }
      empty_title="Условия ещё не добавлены."
    >
      <:col :let={{condition, _index}} label="Показатель">
        {metric_label(condition["metric"])}
      </:col>
      <:col :let={{condition, _index}} label="Сравнение">
        {operator_label(condition["op"])}
      </:col>
      <:col :let={{condition, _index}} label="Значение">{condition_value(condition)}</:col>
      <:action :let={{condition, index}} :if={@editable}>
        <button
          type="button"
          phx-click="remove_condition"
          phx-value-index={index}
          class="staff-button staff-button-ghost staff-icon-button text-error"
          aria-label={"Убрать условие: #{metric_label(condition["metric"])}"}
          title="Убрать условие"
        >
          <.icon name="hero-trash" class="size-4" />
        </button>
      </:action>
    </.table>
    """
  end

  attr :preview, :any, required: true

  defp audience_preview(assigns) do
    ~H"""
    <.card id="segment-audience-preview" class="space-y-3 p-4" aria-busy={@preview == :loading}>
      <h3 class="font-semibold">Предпросмотр аудитории</h3>
      <div role="status">
        <%= case @preview do %>
          <% %{count: count} -> %>
            <p class="text-sm staff-muted">Подходит клиентов</p>
            <p id="segment-audience-count" class="text-2xl font-semibold tabular-nums">{count}</p>
          <% :loading -> %>
            <span class="sr-only">Считаем аудиторию…</span>
            <.skeleton class="h-4 w-32" />
            <.skeleton class="mt-2 h-7 w-20" />
          <% :error -> %>
            <p class="text-sm text-error">
              Предпросмотр недоступен. Измените условия, чтобы повторить расчёт.
            </p>
          <% _ -> %>
            <p class="text-sm staff-muted">Укажите охват и заполните хотя бы одно условие.</p>
        <% end %>
      </div>
      <.table
        :if={is_map(@preview) && @preview.clients != []}
        id="segment-audience-sample"
        rows={@preview.clients}
      >
        <:col :let={client} label="Имя">{client.name || client.phone}</:col>
        <:col :let={client} label="Телефон">{client.phone}</:col>
      </.table>
      <p :if={is_map(@preview) && @preview.clients != []} class="text-xs staff-muted">
        Показано до пяти участников по текущим данным.
      </p>
    </.card>
    """
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="segments-toolbar" title="Сегменты">
      <:filters :if={
        @live_action == :show and not is_nil(@group) and @active_tab == "clients" and
          not is_nil(@client_page)
      }>
        <div class="flex min-w-0 flex-wrap items-center gap-2 min-[800px]:flex-nowrap">
          <div :if={@group.kind == :manual and @can_manage} class="flex shrink-0 gap-1">
            <.link
              patch={
                ~p"/staff/segments/#{@group.id}?#{client_query(@client_params, %{"mode" => "members", "page" => "1"})}"
              }
              class={[
                "staff-button staff-button-sm",
                @client_page.mode == "members" && "staff-button-primary",
                @client_page.mode != "members" && "staff-button-outline"
              ]}
            >В сегменте</.link>
            <.link
              patch={
                ~p"/staff/segments/#{@group.id}?#{client_query(@client_params, %{"mode" => "available", "page" => "1"})}"
              }
              class={[
                "staff-button staff-button-sm",
                @client_page.mode == "available" && "staff-button-primary",
                @client_page.mode != "available" && "staff-button-outline"
              ]}
            >Добавить клиентов</.link>
          </div>
          <.form
            for={@client_filter_form}
            id="segment-client-search"
            phx-change="client_search"
            phx-submit="client_search"
            role="search"
            class="min-w-40 flex-1 [&_fieldset]:mb-0 [&_fieldset]:pb-0"
          >
            <label for="filter_search" class="sr-only">Поиск по имени или телефону</label>
            <.input
              field={@client_filter_form[:search]}
              id="filter_search"
              type="search"
              placeholder="Поиск по имени или телефону"
              maxlength="100"
              phx-debounce="350"
              aria-describedby={@client_search_error && "segment-client-search-error"}
              class="staff-input staff-input-sm w-full"
            />
          </.form>
        </div>
      </:filters>
      <:more_actions :if={@live_action == :show and not is_nil(@group) and @can_manage}>
        <.link
          id="segment-edit-link"
          navigate={~p"/staff/segments/#{@group.id}/edit"}
          class="staff-button staff-button-ghost staff-button-sm justify-start"
        >Изменить</.link>
        <button
          :if={@active_tab == "settings" and @group.kind == :dynamic}
          id="segment-recalculate-now"
          type="button"
          phx-click="recalculate_segment"
          phx-disable-with="Запускаем…"
          class="staff-button staff-button-ghost staff-button-sm justify-start"
        >{if @calculation && @calculation.state in [:queued, :running],
          do: "Проверить расчёт",
          else: "Рассчитать сейчас"}</button>
      </:more_actions>
      <:primary_action :if={@can_manage and @live_action not in [:new, :edit]}>
        <.link
          navigate={~p"/staff/segments/new"}
          class="staff-button staff-button-primary staff-button-sm"
        >Создать сегмент</.link>
      </:primary_action>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <section :if={@live_action == :index} id="segment-list" class="space-y-3">
        <div
          id="segment-type-help"
          class="rounded-xl border border-base-300 bg-base-200 p-4 text-sm text-base-content/75"
        >
          <strong>Ручной:</strong>
          выбираете клиентов сами. <strong>Динамический:</strong>
          клиенты подбираются по условиям выполненных заказов; состав обновляется фоновым пересчётом, обычно раз в сутки.
        </div>
        <.table id="segment-cards" rows={@streams.groups} show_column_chooser={false}>
          <:col :let={{_id, group}} label="Сегмент">
            <.link
              navigate={
                ~p"/staff/segments/#{group.id}?#{if(@after_id, do: %{"after" => @after_id}, else: %{})}"
              }
              class="font-medium hover:underline"
            >
              {group.name}
            </.link>
          </:col>
          <:col :let={{_id, group}} label="Тип">
            <span class="staff-badge">{if group.kind == :manual, do: "Ручной", else: "Динамический"}</span>
          </:col>
          <:col :let={{_id, group}} label="Область">
            {if group.scope == :franchise,
              do: "Вся сеть",
              else: Enum.map_join(group.branches, ", ", & &1.name)}
          </:col>
          <:col :let={{_id, group}} label="Последний пересчёт">
            {segment_refresh_label(group)}
          </:col>
          <:action :let={{_id, group}} :if={@can_manage}>
            <.link
              navigate={~p"/staff/segments/#{group.id}/edit"}
              class="staff-button staff-button-ghost staff-icon-button"
              aria-label={"Изменить #{group.name}"}
              title="Изменить"
            >
              <.icon name="hero-pencil-square" class="size-4" />
            </.link>
            <button
              :if={group.kind == :dynamic}
              type="button"
              phx-click="recalculate_list_segment"
              phx-value-id={group.id}
              phx-disable-with="…"
              class="staff-button staff-button-ghost staff-icon-button"
              aria-label={"Пересчитать #{group.name}"}
              title="Рассчитать сейчас"
            >
              <.icon name="hero-arrow-path" class="size-4" />
            </button>
          </:action>
        </.table>
        <.empty_state :if={@groups_empty} title="Сегментов пока нет." />
      </section>
      <nav
        :if={@live_action == :index && (@after_id || @last_group_id)}
        data-slot="pagination"
        aria-label={gettext("Pagination")}
        class="flex justify-end"
      >
        <ul data-slot="pagination-content" class="flex flex-wrap items-center gap-1">
          <li :if={@after_id} data-slot="pagination-item">
            <.pagination_link path={~p"/staff/segments"} label="К началу списка">
              К началу списка
            </.pagination_link>
          </li>
          <li :if={@last_group_id} data-slot="pagination-item">
            <.pagination_link
              path={~p"/staff/segments?after=#{@last_group_id}"}
              label="Следующая страница"
              rel="next"
            >
              Следующая страница <.icon name="hero-chevron-right" class="size-4" />
            </.pagination_link>
          </li>
        </ul>
      </nav>

      <section
        :if={@live_action in [:new, :edit]}
        id="segment-wizard"
        class="space-y-4"
      >
        <.link navigate={~p"/staff/segments"} class="staff-button staff-button-ghost">
          <.icon name="hero-arrow-left" class="size-4" /> Все сегменты
        </.link>
        <div class="grid items-start gap-4 xl:grid-cols-[minmax(0,2fr)_minmax(18rem,1fr)]">
          <.card :if={!@reviewing} class="min-w-0 p-4 sm:p-6">
            <h2 class="mb-2 text-xl font-semibold">Настройки сегмента</h2>
            <p class="mb-5 text-sm text-base-content/70">
              Укажите тип, охват и условия, затем проверьте результат.
            </p>
            <.form
              for={@form}
              id="segment-settings-form"
              phx-change="change_settings"
              data-staff-dirty
              phx-submit="submit_settings"
              class="space-y-5"
            >
              <div>
                <.input field={@form[:name]} type="text" label="Название" required />
                <p :if={@name_error} class="text-sm text-error" role="alert">{@name_error}</p>
              </div>
              <div :if={@live_action == :new}>
                <.input
                  field={@form[:kind]}
                  type="select"
                  label="Тип"
                  options={[{"Ручной", "manual"}, {"Динамический", "dynamic"}]}
                />
                <p class="text-sm text-base-content/70">
                  <strong>Ручной:</strong>
                  создаётся пустым; клиентов добавите после сохранения. <strong>Динамический:</strong>
                  состав рассчитывается по условиям выполненных заказов.
                </p>
              </div>
              <div :if={@live_action == :new}>
                <.input
                  field={@form[:scope]}
                  type="select"
                  label="Охват"
                  options={
                    [{"Выбранные филиалы", "branches"}] ++
                      if(Identity.can?(@current_staff, "segments.network"),
                        do: [{"Вся сеть", "franchise"}],
                        else: []
                      )
                  }
                />
                <p class="text-sm text-base-content/70">
                  Выберите филиалы или охватите всю доступную сеть.
                </p>
              </div>
              <p :if={@live_action == :edit} class="text-sm text-base-content/70">
                Тип и охват сохраняются после создания.
              </p>
              <fieldset
                :if={@draft["scope"] == "branches"}
                id="segment-branches"
                class="space-y-2 border-t border-base-300 pt-3"
              >
                <legend class="text-sm font-medium">Филиалы</legend>
                <div class="grid gap-x-4 gap-y-2 sm:grid-cols-2">
                  <label
                    :for={branch <- @branches}
                    :if={@live_action == :new or branch.id in @selected_branches}
                    class="flex min-h-9 items-center gap-2 text-sm"
                  >
                    <input
                      id={"branch-#{branch.id}"}
                      type="checkbox"
                      class="staff-checkbox"
                      phx-click="toggle_branch"
                      phx-value-id={branch.id}
                      checked={branch.id in @selected_branches}
                      disabled={@live_action == :edit}
                    />
                    {branch.name}
                  </label>
                </div>
                <p :if={@scope_error} class="text-sm text-error" role="alert">{@scope_error}</p>
              </fieldset>
              <div :if={@draft["kind"] == "dynamic"} id="segment-conditions" class="space-y-3">
                <h3 class="font-semibold">Условия</h3>
                <p class="text-sm text-base-content/70">
                  Учитываются только выполненные заказы. Суммы вводятся в рублях; срок с последнего заказа — полные сутки.
                </p>
                <.input
                  field={@form[:match]}
                  type="select"
                  label="Совпадение условий"
                  options={[{"Все условия", "all"}, {"Любое условие", "any"}]}
                />
                <p class="text-sm text-base-content/70">
                  «Все» — каждое условие обязательно. «Любое» — достаточно одного.
                </p>
                <div class="grid gap-3 md:grid-cols-[minmax(0,1fr)_minmax(0,1fr)_minmax(7rem,0.7fr)_auto] md:items-end [&_fieldset]:mb-0 [&_fieldset]:pb-0">
                  <.input
                    field={@condition_form[:metric]}
                    type="select"
                    label="Показатель"
                    options={[
                      {"Дней с последнего заказа", "days_since_last_order"},
                      {"Количество заказов", "order_count"},
                      {"Сумма покупок", "total_spent"},
                      {"Средний чек", "avg_check"}
                    ]}
                  />
                  <.input
                    field={@condition_form[:op]}
                    type="select"
                    label="Сравнение"
                    options={[{"Равно", "eq"}, {"Не меньше", "gte"}, {"Не больше", "lte"}]}
                  />
                  <.input
                    field={@condition_form[:value]}
                    type="number"
                    label={
                      if @condition_metric in ["total_spent", "avg_check"],
                        do: "Сумма, ₽",
                        else: "Значение"
                    }
                    min="0"
                    phx-debounce="350"
                    step={if @condition_metric in ["total_spent", "avg_check"], do: "0.01", else: "1"}
                  />
                  <button
                    type="button"
                    phx-click="add_condition"
                    class="staff-button staff-button-outline w-full md:w-auto"
                    phx-disable-with="Добавляем…"
                  >Добавить условие</button>
                </div>
                <p :if={@condition_error} id="condition-error" class="text-sm text-error" role="alert">
                  {@condition_error}
                </p>
                <p class="text-xs text-base-content/60">
                  Если строка заполнена, «Проверить» добавит её автоматически.
                </p>
                <.conditions_table id="segment-condition-rows" conditions={@conditions} editable />
              </div>
              <button
                id="segment-review"
                type="submit"
                name="action"
                value="review"
                class="staff-button staff-button-primary"
                phx-disable-with="Проверяем…"
              >Проверить</button>
            </.form>
          </.card>
          <.card :if={@reviewing} id="segment-review-panel" class="min-w-0 space-y-4 p-4 sm:p-6">
            <h2 class="text-xl font-semibold">Проверьте сегмент</h2>
            <p>
              {@draft["name"]} · {if @draft["kind"] == "manual", do: "Ручной", else: "Динамический"}
            </p>
            <p>
              Охват: {if @draft["scope"] == "franchise",
                do: "Все доступные филиалы",
                else: branch_names(@branches, @selected_branches)}
            </p>
            <p :if={@draft["kind"] == "manual" and @live_action == :new}>
              Сегмент будет пустым. Добавьте клиентов после сохранения во вкладке «Клиенты».
            </p>
            <p :if={@draft["kind"] == "manual" and @live_action == :edit}>
              Состав участников сохранится. Изменить его можно во вкладке «Клиенты».
            </p>
            <div
              :if={@draft["kind"] == "dynamic"}
              class="rounded-xl border border-base-300 bg-base-200 p-4"
            >
              <p class="font-medium">
                {if @draft["match"] == "all", do: "Все условия", else: "Любое условие"} · {length(
                  @conditions
                )} услов.
              </p>
              <.conditions_table id="segment-review-conditions" conditions={@conditions} />
              <p class="mt-3 text-xs text-base-content/65">
                Состав обновляется фоновым пересчётом, обычно раз в сутки.
              </p>
            </div>
            <div
              :if={@policy_impact}
              id="segment-policy-impact"
              class="rounded-xl border border-warning/40 bg-warning/10 p-4 text-sm text-base-content"
            >
              <p>
                Изменение затронет действующие политики. Новые условия применятся к будущим проверкам; прошлые выдачи сохранятся.
              </p>
              <ul class="mt-2 list-disc pl-5">
                <li :for={policy <- @policy_impact.policies}>
                  <.link
                    :if={Identity.can?(@current_staff, "marketing.read")}
                    navigate={~p"/staff/marketing/#{policy.id}"}
                    class="staff-link staff-link-primary"
                  >{policy.name}</.link>
                  <span :if={not Identity.can?(@current_staff, "marketing.read")}>{policy.name}</span>
                </li>
              </ul>
              <p class="mt-2 font-medium">
                Нажмите «Подтвердить и сохранить», чтобы применить изменение.
              </p>
            </div>
            <div class="flex flex-wrap gap-2">
              <button type="button" phx-click="back" class="staff-button staff-button-ghost">Изменить настройки</button>
              <button
                id="segment-save"
                type="button"
                phx-click="save"
                class="staff-button staff-button-primary"
                phx-disable-with="Сохраняем…"
              >{if @policy_impact, do: "Подтвердить и сохранить", else: "Сохранить"}</button>
            </div>
          </.card>
          <.audience_preview :if={@draft["kind"] == "dynamic"} preview={@audience_preview} />
          <.card :if={@draft["kind"] == "manual" and !@reviewing} class="space-y-2 p-4">
            <h3 class="font-semibold">Аудитория</h3>
            <p class="text-sm staff-muted">
              {if @live_action == :new,
                do: "У нового сегмента пока 0 участников. Добавьте клиентов после сохранения.",
                else:
                  "Текущий состав доступен во вкладке «Клиенты» и сохранится после изменения названия."}
            </p>
            <.link
              :if={@group}
              navigate={~p"/staff/segments/#{@group.id}?tab=clients"}
              class="staff-button staff-button-ghost"
            >Открыть участников</.link>
          </.card>
        </div>
      </section>

      <section
        :if={@live_action == :show and @group}
        id="segment-detail"
        class="staff-card space-y-5 p-4 sm:p-6"
      >
        <.link
          navigate={~p"/staff/segments?#{if(@after_id, do: %{"after" => @after_id}, else: %{})}" <> "#groups-#{@group.id}"}
          class="staff-button staff-button-ghost"
        ><.icon name="hero-arrow-left" class="size-4" /> Все сегменты</.link>
        <div class="space-y-2">
          <h2 class="break-words text-2xl font-semibold">{@group.name}</h2>
          <div class="flex flex-wrap items-center gap-2 text-sm staff-muted">
            <span class="staff-badge">{if @group.kind == :manual, do: "Ручной", else: "Динамический"}</span>
            <span>
              {if @group.scope == :franchise,
                do: "Вся сеть",
                else: Enum.map_join(@group.branches, ", ", & &1.name)}
            </span>
          </div>
        </div>
        <div
          class="inline-flex flex-wrap gap-1 rounded-[var(--staff-radius)] bg-base-200 p-1"
          role="tablist"
          aria-label="Раздел сегмента"
        >
          <.link
            patch={
              if @active_tab == "settings",
                do: ~p"/staff/segments/#{@group.id}",
                else: ~p"/staff/segments/#{@group.id}?tab=settings"
            }
            class={["staff-button", @active_tab != "settings" && "staff-button-ghost"]}
            role="tab"
            aria-selected={@active_tab == "settings"}
          >Параметры</.link>
          <.link
            patch={
              if @active_tab == "clients",
                do: ~p"/staff/segments/#{@group.id}",
                else: ~p"/staff/segments/#{@group.id}?tab=clients"
            }
            class={["staff-button", @active_tab != "clients" && "staff-button-ghost"]}
            role="tab"
            aria-selected={@active_tab == "clients"}
          >Клиенты</.link>
        </div>
        <div :if={@active_tab == "settings"} id="segment-settings" class="space-y-4">
          <p :if={@group.kind == :manual} class="text-sm text-base-content/70">
            Вы сами добавляете и убираете участников во вкладке «Клиенты».
          </p>
          <div
            :if={@group.kind == :dynamic and @group.rules}
            class="rounded-xl border border-base-300 bg-base-200 p-4"
          >
            <h3 class="font-semibold">Условия отбора</h3>
            <p class="mt-1 text-sm text-base-content/70">
              {if @group.rules["match"] == "all",
                do: "Нужно выполнить все условия",
                else: "Достаточно любого условия"}. Учитываются выполненные заказы.
            </p>
            <.conditions_table id="segment-saved-conditions" conditions={@group.rules["conditions"]} />
            <p class="mt-2 text-xs text-base-content/65">
              Состав обновляется фоновым пересчётом, обычно раз в сутки.
            </p>
          </div>
          <p :if={@group.kind == :dynamic} class="text-sm">
            Последнее обновление: {segment_refresh_label(@group)}
          </p>
          <div :if={@group.kind == :dynamic} class="flex flex-wrap items-center gap-3">
            <p :if={@calculation} id="segment-calculation-status" class="text-sm" role="status">
              {case @calculation.state do
                :queued -> "Пересчёт поставлен в очередь"
                :running -> "Пересчёт выполняется"
                :ready -> "Состав обновлён"
                :error -> "Не удалось обновить состав"
                _ -> ""
              end}
            </p>
          </div>
          <p :if={@group.last_refresh_error} class="text-sm text-error">
            Последнее обновление не удалось: {@group.last_refresh_error}
          </p>
        </div>
        <div :if={@active_tab == "clients" and @client_page} id="segment-clients" class="space-y-4">
          <p class="text-sm text-base-content/70">
            {cond do
              @group.kind == :dynamic ->
                "Состав рассчитывается по условиям и обновляется фоновым пересчётом."

              @can_manage ->
                "Здесь можно посмотреть состав и вручную добавить или убрать клиентов."

              true ->
                "Состав ручного сегмента."
            end}
          </p>
          <p
            :if={@client_search_error}
            id="segment-client-search-error"
            class="text-sm text-error"
            role="alert"
          >
            {@client_search_error}
          </p>
          <div class="flex flex-wrap items-center justify-between gap-3">
            <p class="text-sm text-base-content/70">
              {if @client_page.mode == "members", do: "В сегменте", else: "Можно добавить"}: {@client_page.total_count} · по 20 на странице
            </p>
            <div id="segment-clients-pagination-top" class="min-w-60 flex-1 sm:max-w-sm">
              <.client_pager page={@client_page} />
            </div>
          </div>
          <.modal
            :if={@pending_member}
            id="segment-member-impact"
            show
            title={pending_member_label(@pending_member, @client_page.clients)}
            on_cancel={JS.push("cancel_member")}
          >
            <p class="mt-3 text-sm staff-muted">
              Изменение состава затронет действующие политики. Прошлые выдачи сохранятся.
            </p>
            <ul class="mt-2 list-disc pl-5 text-sm">
              <li :for={policy <- @policy_impact.policies}>
                <.link
                  :if={Identity.can?(@current_staff, "marketing.read")}
                  navigate={~p"/staff/marketing/#{policy.id}"}
                  class="staff-link staff-link-primary"
                >{policy.name}</.link>
                <span :if={not Identity.can?(@current_staff, "marketing.read")}>{policy.name}</span>
              </li>
            </ul>
            <div class="mt-4 flex flex-wrap justify-end gap-2">
              <button type="button" phx-click="cancel_member" class="staff-button">Отмена</button>
              <button
                id="segment-confirm-member"
                type="button"
                phx-click="confirm_member"
                class="staff-button staff-button-primary"
                phx-disable-with="Применяем…"
              >Подтвердить изменение</button>
            </div>
          </.modal>
          <nav
            id="segment-client-sort-mobile"
            class="flex gap-2 sm:hidden"
            aria-label="Сортировка клиентов"
          >
            <.link
              patch={client_sort_path(@group.id, @client_params, @client_page, "name")}
              aria-current={@client_page.sort == "name" && "true"}
              aria-label={client_sort_label(@client_page, "name", "Имя")}
              class="staff-button staff-button-ghost staff-button-sm"
            >Имя
            <span :if={@client_page.sort == "name"} aria-hidden="true">{client_sort_arrow(
              @client_page
            )}</span></.link>
            <.link
              patch={client_sort_path(@group.id, @client_params, @client_page, "phone")}
              aria-current={@client_page.sort == "phone" && "true"}
              aria-label={client_sort_label(@client_page, "phone", "Телефон")}
              class="staff-button staff-button-ghost staff-button-sm"
            >Телефон
            <span :if={@client_page.sort == "phone"} aria-hidden="true">{client_sort_arrow(
              @client_page
            )}</span></.link>
          </nav>
          <.table
            id="segment-client-rows"
            rows={@client_page.clients}
            row_id={fn client -> "client-row-#{client.id}" end}
            sort_path={
              fn field -> client_sort_path(@group.id, @client_params, @client_page, field) end
            }
            sort_current={@client_page.sort}
            sort_direction={@client_page.direction}
            show_column_chooser={false}
          >
            <:col :let={client} label="Имя" sort="name">
              <.link
                :if={Identity.can?(@current_staff, "clients.read")}
                navigate={
                  ~p"/staff/clients/#{client.id}?#{client_card_query(@client_params, @group.id, @after_id)}"
                }
                class="font-medium hover:underline"
              >{client.name || client.phone}</.link>
              <span :if={not Identity.can?(@current_staff, "clients.read")} class="font-medium">{client.name ||
                client.phone}</span>
            </:col>
            <:col :let={client} label="Телефон" sort="phone">
              {client.phone}
            </:col>
            <:action :let={client} :if={@group.kind == :manual and @can_manage}>
              <button
                type="button"
                phx-click={
                  if @client_page.mode == "available", do: "add_member", else: "remove_member"
                }
                phx-value-id={client.id}
                class={[
                  "staff-button staff-button-sm",
                  if(@client_page.mode == "available",
                    do: "staff-button-outline",
                    else: "staff-button-ghost text-error"
                  )
                ]}
                phx-disable-with="Обновляем…"
              >{if @client_page.mode == "available", do: "Добавить", else: "Убрать"}</button>
            </:action>
          </.table>
          <p :if={@client_page.clients == []} class="text-sm text-base-content/65">
            {cond do
              @client_page.search != "" ->
                "По этому запросу клиентов нет. Попробуйте другое имя или телефон."

              @client_page.mode == "available" ->
                "Все подходящие клиенты уже в сегменте или недоступны для добавления."

              @group.kind == :dynamic ->
                "Совпадений пока нет или первый пересчёт ещё не завершён."

              @can_manage ->
                "Здесь пока нет клиентов. Откройте «Добавить клиентов»."

              true ->
                "Здесь пока нет клиентов."
            end}
          </p>
          <div id="segment-clients-pagination-bottom"><.client_pager page={@client_page} /></div>
        </div>
      </section>
    </div>
    """
  end
end
