defmodule DelivestWeb.Staff.ClientLive.Clients do
  use DelivestWeb, :live_view

  alias Delivest.Identity
  alias Delivest.Identity.Client
  alias DelivestWeb.Staff.PaginationPolicy
  alias DelivestWeb.Staff.ClientLive.ClientFormComponent
  import DelivestWeb.Staff.FoundationComponents, only: [filter_bar: 1, status_badge: 1]

  on_mount {DelivestWeb.Hooks.Permission, "clients.read"}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       client_to_delete: nil,
       search: "",
       selected_status: nil
     )
     |> stream(:clients, [])}
  end

  @impl true
  def handle_params(params, url, socket) do
    flop_params = prepare_flop_params(params)

    case Identity.list_clients(socket.assigns.current_staff, flop_params) do
      {:ok, {clients, meta}} ->
        canonical_page = PaginationPolicy.page(params["page"], meta.total_count, meta.page_size)

        if (is_binary(params["page"]) and to_string(canonical_page) != params["page"]) or
             (is_binary(params["page_size"]) and
                to_string(meta.page_size) != to_string(params["page_size"])) do
          {:noreply,
           push_patch(socket,
             to: PaginationPolicy.canonical_url(url, canonical_page, meta.page_size)
           )}
        else
          socket =
            socket
            |> assign(
              meta: meta,
              search: Map.get(params, "search", ""),
              selected_status: Flop.Filter.get_value(meta.flop.filters, :status)
            )
            |> stream(:clients, clients, reset: true)
            |> apply_action(socket.assigns.live_action, params)

          {:noreply, socket}
        end

      {:error, :forbidden} ->
        {:noreply, redirect(socket, to: ~p"/staff")}

      {:error, _meta} ->
        {:noreply, push_patch(socket, to: ~p"/staff/clients")}
    end
  end

  defp prepare_flop_params(params) do
    params =
      params
      |> Map.put("page_size", PaginationPolicy.size(params["page_size"]))
      |> Map.put("page", PaginationPolicy.page(params["page"], nil, 20))

    case Map.get(params, "search") do
      val when val in [nil, ""] ->
        params

      val ->
        filters = Map.get(params, "filters", %{})
        next_idx = map_size(filters)

        new_filters =
          Map.put(filters, to_string(next_idx), %{
            "field" => "search_term",
            "op" => "ilike",
            "value" => String.trim(val)
          })

        Map.put(params, "filters", new_filters)
    end
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: gettext("Clients List"), client: nil)
  end

  defp apply_action(socket, :new, _params) do
    if Identity.can?(socket.assigns.current_staff, "clients.create") do
      assign(socket, page_title: gettext("Create Client"), client: %Client{})
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to create clients."))
      |> push_patch(to: ~p"/staff/clients")
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    if Identity.can?(socket.assigns.current_staff, "clients.update") do
      case Identity.get_client(socket.assigns.current_staff, id) do
        {:ok, %Client{} = client} ->
          assign(socket, page_title: gettext("Edit Client"), client: client)

        _ ->
          push_patch(socket, to: ~p"/staff/clients")
      end
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to edit clients."))
      |> push_patch(to: ~p"/staff/clients")
    end
  end

  @impl true
  def handle_event("filter", params, socket) do
    search = params["search"]
    status = params["status"]

    filters =
      []
      |> maybe_add_filter(:status, "==", status)
      |> map_to_flop_format()

    query_params =
      build_query_params(socket.assigns, %{
        "search" => search,
        "filters" => filters,
        "page" => 1
      })

    {:noreply, push_patch(socket, to: ~p"/staff/clients?#{query_params}")}
  end

  def handle_event("update_page_size", %{"page_size" => size}, socket) do
    params = build_query_params(socket.assigns, %{"page_size" => size, "page" => 1})
    {:noreply, push_patch(socket, to: ~p"/staff/clients?#{params}")}
  end

  def handle_event("delete_click", %{"id" => id}, socket) do
    if Identity.can?(socket.assigns.current_staff, "clients.delete") do
      case Identity.get_client(socket.assigns.current_staff, id) do
        {:ok, client} ->
          {:noreply, assign(socket, client_to_delete: client)}

        _ ->
          {:noreply, socket}
      end
    else
      {:noreply,
       socket
       |> put_flash(:error, gettext("You don't have permission to delete clients."))
       |> push_patch(to: ~p"/staff/clients")}
    end
  end

  def handle_event(
        "confirm_delete",
        _,
        %{assigns: %{client_to_delete: %Client{} = client}} = socket
      ) do
    case Identity.soft_delete_client(Identity.fresh_staff(socket.assigns.current_staff), client) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Client deleted successfully"))
         |> assign(client_to_delete: nil)
         |> refresh_deleted_client_page()}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("Failed to delete client"))}
    end
  end

  def handle_event("confirm_delete", _, socket), do: {:noreply, socket}

  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, client_to_delete: nil)}
  end

  @impl true
  def handle_info({ClientFormComponent, {:saved, client}}, socket) do
    action = socket.assigns.live_action

    msg =
      case action do
        :new -> gettext("Client created successfully")
        :edit -> gettext("Client updated successfully")
        _ -> gettext("Client saved successfully")
      end

    {:noreply,
     socket
     |> put_flash(:info, msg)
     |> stream_insert(:clients, client)
     |> push_patch(to: ~p"/staff/clients?#{build_query_params(socket.assigns, %{})}")}
  end

  defp maybe_add_filter(filters, _field, _op, val) when val in [nil, ""], do: filters

  defp maybe_add_filter(filters, field, op, val) do
    [%{"field" => to_string(field), "op" => op, "value" => val} | filters]
  end

  defp map_to_flop_format(list_of_filters) do
    list_of_filters
    |> Enum.with_index()
    |> Map.new(fn {filter, idx} -> {to_string(idx), filter} end)
  end

  defp refresh_deleted_client_page(socket) do
    meta = socket.assigns.meta

    page =
      if meta.total_count - 1 <= (meta.current_page - 1) * meta.page_size,
        do: max(meta.current_page - 1, 1),
        else: meta.current_page

    push_patch(socket,
      to: ~p"/staff/clients?#{build_query_params(socket.assigns, %{"page" => page})}"
    )
  end

  defp build_query_params(assigns, overrides) do
    meta = assigns.meta

    order_by =
      meta.flop.order_by
      |> List.wrap()
      |> Enum.map(&to_string/1)

    order_directions =
      meta.flop.order_directions
      |> List.wrap()
      |> Enum.map(&to_string/1)

    filters_for_query =
      meta.flop.filters
      |> List.wrap()
      |> Enum.reject(&(&1.field == :search_term))
      |> Enum.map(&Map.from_struct/1)
      |> map_to_flop_format()

    %{
      "search" => assigns.search,
      "page" => meta.current_page,
      "page_size" => meta.page_size,
      "order_by" => order_by,
      "order_directions" => order_directions,
      "filters" => filters_for_query
    }
    |> Map.merge(overrides)
    |> Enum.reject(fn {_, v} -> is_nil(v) or v == "" or v == [] or v == %{} end)
    |> Map.new()
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_toolbar id="clients-toolbar" more_icon_only>
      <:more_actions>
        <.table_columns_menu
          id="clients"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "name", label: gettext("Name")},
            %{key: "phone", label: gettext("Phone")},
            %{key: "status", label: gettext("Status")},
            %{key: "inserted_at", label: gettext("Created At"), secondary: true}
          ]}
        />
      </:more_actions>
      <:filters>
        <.filter_bar
          id="clients-filter"
          form_id="clients-filter-form"
          query={@search}
          query_name="search"
          query_input_id="clients-search"
          query_placeholder={gettext("Search by name or phone...")}
          reset_path={~p"/staff/clients"}
          history_filters={%{status: @selected_status}}
          event="filter"
          active={not is_nil(@selected_status)}
          compact
        >
          <:filter>
            <.select_control id="client-clients-status">
              <select
                id="client-clients-status"
                name="status"
                aria-label={gettext("Status")}
                class="staff-select staff-select-sm w-full shrink-0 sm:w-40"
              >
                <option value="">{gettext("All statuses")}</option>
                <option value="active" selected={to_string(@selected_status) == "active"}>
                  {gettext("Active")}
                </option>
                <option value="blocked" selected={to_string(@selected_status) == "blocked"}>
                  {gettext("Blocked")}
                </option>
              </select>
            </.select_control>
          </:filter>
        </.filter_bar>
      </:filters>
      <:primary_action>
        <.button
          :if={Identity.can?(@current_staff, "clients.create")}
          variant="primary"
          patch={~p"/staff/clients/new?#{build_query_params(assigns, %{})}"}
          aria-label={gettext("Create Client")}
        >
          <.icon name="hero-user-plus" class="size-4" />{gettext("Create")}
        </.button>
      </:primary_action>
    </.page_toolbar>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <% path_fn = fn overrides -> ~p"/staff/clients?#{build_query_params(assigns, overrides)}" end %>

      <nav class="flex flex-wrap gap-1 sm:hidden" aria-label={gettext("Sort clients")}>
        <.button
          :for={
            {label, field} <- [
              {gettext("Name"), :name},
              {gettext("Phone"), :phone},
              {gettext("Status"), :status},
              {gettext("Created At"), :inserted_at}
            ]
          }
          variant="outline"
          patch={path_fn.(sort_params(@meta.flop, field))}
          aria-current={List.first(@meta.flop.order_by || []) == field && "true"}
        >
          {label}
          <.icon
            :if={List.first(@meta.flop.order_by || []) == field}
            name={
              if List.first(@meta.flop.order_directions || []) == :desc,
                do: "hero-arrow-down",
                else: "hero-arrow-up"
            }
            class="size-3"
          />
        </.button>
      </nav>

      <.table
        id="clients"
        show_column_chooser={false}
        rows={@streams.clients}
        meta={@meta}
        path_fn={path_fn}
        empty_title={
          if @search == "" and is_nil(@selected_status),
            do: gettext("No records yet"),
            else: gettext("Nothing found")
        }
      >
        <:col :let={{_id, client}} label={gettext("Name")} sort="name">
          <.link
            navigate={
              ~p"/staff/clients/#{client.id}?#{build_query_params(assigns, %{"return_row" => "true"})}"
            }
            class="font-medium hover:underline"
          >
            {client.name || "—"}
          </.link>
        </:col>

        <:col :let={{_id, client}} label={gettext("Phone")} sort="phone">
          <span class="tabular-nums">{client.phone}</span>
        </:col>

        <:col :let={{_id, client}} label={gettext("Status")} sort="status">
          <%= case client.status do %>
            <% :active -> %>
              <.status_badge
                id={"client-status-#{client.id}"}
                label={gettext("Active")}
                tone={:success}
                class="staff-badge-sm whitespace-nowrap"
              />
            <% :guest -> %>
              <.status_badge
                id={"client-status-#{client.id}"}
                label={gettext("Guest")}
                tone={:info}
                class="staff-badge-sm whitespace-nowrap"
              />
            <% :blocked -> %>
              <.status_badge
                id={"client-status-#{client.id}"}
                label={gettext("Blocked")}
                tone={:error}
                class="staff-badge-sm whitespace-nowrap"
              />
            <% _ -> %>
              <.status_badge
                id={"client-status-#{client.id}"}
                label={to_string(client.status)}
                class="staff-badge-sm staff-badge-ghost"
              />
          <% end %>
        </:col>

        <:col :let={{_id, client}} label={gettext("Created At")} sort="inserted_at" secondary>
          <span class="text-sm opacity-60">
            {Calendar.strftime(client.inserted_at, "%d.%m.%Y %H:%M")}
          </span>
        </:col>

        <:action :let={{_id, client}}>
          <div class="flex justify-end gap-2">
            <.button
              :if={Identity.can?(@current_staff, "clients.update")}
              variant="icon"
              patch={~p"/staff/clients/#{client.id}/edit?#{build_query_params(assigns, %{})}"}
              title={gettext("Edit")}
              aria-label={gettext("Edit")}
            >
              <.icon name="hero-pencil-square" class="size-4" />
            </.button>
            <.button
              :if={Identity.can?(@current_staff, "clients.delete")}
              variant="icon"
              phx-click="delete_click"
              type="button"
              phx-value-id={client.id}
              class="text-error"
              title={gettext("Delete")}
              aria-label={gettext("Delete")}
            >
              <.icon name="hero-trash" class="size-4" />
            </.button>
          </div>
        </:action>
      </.table>

      <div class="flex justify-end">
        <.pagination meta={@meta} path_fn={path_fn} />
      </div>

      <.slide_over
        id="client-slideover"
        show={@live_action in [:new, :edit]}
        title={@page_title}
        on_close={JS.patch(~p"/staff/clients?#{build_query_params(assigns, %{})}")}
      >
        <.live_component
          :if={@client}
          module={ClientFormComponent}
          id={@client.id || :new}
          action={@live_action}
          client={@client}
          current_staff={@current_staff}
          patch={~p"/staff/clients?#{build_query_params(assigns, %{})}"}
        />
      </.slide_over>

      <.modal
        id="delete-client-modal"
        show={@client_to_delete != nil}
        title={gettext("Delete Client")}
        description={
          gettext("Are you sure you want to delete this client? This action cannot be easily undone.")
        }
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_delete")}
        on_confirm={JS.push("confirm_delete")}
      />
    </div>
    """
  end

  defp sort_params(flop, field) do
    direction =
      if List.first(flop.order_by || []) == field and
           List.first(flop.order_directions || []) == :asc,
         do: "desc",
         else: "asc"

    %{"order_by" => [to_string(field)], "order_directions" => [direction]}
  end
end
