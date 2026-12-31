defmodule DelivestWeb.Staff.AdvertisingLive.Index do
  import DelivestWeb.Staff.FoundationComponents, only: [status_badge: 1]
  import DelivestWeb.Staff.MarketingLive.Navigation
  use DelivestWeb, :live_view

  alias Delivest.Advertising.{Link, Links}

  on_mount {DelivestWeb.Hooks.Permission, "statistics.read"}

  @impl true
  def mount(_params, _session, socket) do
    branch_id = socket.assigns.current_branch.id

    case Links.list(socket.assigns.current_staff, branch_id) do
      {:ok, page} ->
        {:ok,
         socket
         |> assign(
           page_title: gettext("Advertising links"),
           form: form(),
           error: nil,
           next_cursor: page.next_cursor,
           has_more: page.has_more,
           links_empty?: page.links == []
         )
         |> stream(:links, page.links)
         |> refresh_links(:links)
         |> attach_refresh(:links)}

      _ ->
        {:ok, redirect(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/statistics")}
    end
  end

  def handle_event("load_more", _, socket) do
    case Links.list(
           socket.assigns.current_staff,
           socket.assigns.current_branch.id,
           socket.assigns.next_cursor
         ) do
      {:ok, page} ->
        {:noreply,
         socket
         |> assign(next_cursor: page.next_cursor, has_more: page.has_more, error: nil)
         |> stream(:links, page.links)}

      _ ->
        {:noreply, assign(socket, error: gettext("Advertising links are unavailable"))}
    end
  end

  @impl true
  def handle_event("validate", %{"link" => attrs}, socket) do
    changeset = Link.changeset(%Link{}, attrs) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(changeset), error: nil)}
  end

  def handle_event("create", %{"link" => attrs}, socket) do
    branch_id = socket.assigns.current_branch.id

    case Links.create(socket.assigns.current_staff, branch_id, attrs) do
      {:ok, link} ->
        {:noreply,
         socket
         |> assign(form: form(), error: nil, links_empty?: false)
         |> stream_insert(:links, link, at: 0)
         |> push_event("staff:form-saved", %{})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(%{changeset | action: :insert}))}

      _ ->
        {:noreply, assign(socket, error: gettext("Advertising links are unavailable"))}
    end
  end

  def handle_event("toggle", %{"id" => id, "enabled" => value}, socket) do
    update_link(
      socket,
      Links.set_enabled(
        socket.assigns.current_staff,
        socket.assigns.current_branch.id,
        id,
        value == "true"
      )
    )
  end

  def handle_event("archive", %{"id" => id}, socket) do
    update_link(
      socket,
      Links.archive(socket.assigns.current_staff, socket.assigns.current_branch.id, id)
    )
  end

  defp update_link(socket, {:ok, link}), do: {:noreply, stream_insert(socket, :links, link)}

  defp update_link(socket, _),
    do: {:noreply, assign(socket, error: gettext("Could not update advertising link"))}

  defp form, do: %Link{} |> Link.changeset(%{}) |> to_form()

  def staff_page_header(assigns) do
    ~H"""
    <.page_header subtitle={@current_branch.name}>
      <:actions>
        <.button variant="primary" type="submit" form="advertising-link-form">{gettext("Create link")}</.button>
      </:actions>
      <:more_actions>
        <.table_columns_menu
          id="advertising-links"
          staff_id={to_string(@current_staff.id)}
          columns={[
            %{key: "column-0", label: gettext("Name")},
            %{key: "column-1", label: gettext("Campaign")},
            %{key: "column-2", label: gettext("Advertising URL")},
            %{key: "column-3", label: gettext("Status")}
          ]}
        />
      </:more_actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.navigation
        staff={@current_staff}
        branches={@staff_branches}
        links={@marketing_branch_links}
        branch={@current_branch}
        active={:links}
        part={:branches}
      />

      <.form
        for={@form}
        id="advertising-link-form"
        phx-change="validate"
        data-staff-dirty
        phx-submit="create"
        data-slot="card"
        class="rounded-box border p-5 grid gap-4 md:grid-cols-2 md:items-end"
      >
        <.input field={@form[:campaign]} type="text" label={gettext("Campaign slug")} required />
        <.input field={@form[:name]} type="text" label={gettext("Link name")} required />
      </.form>
      <p :if={@error} id="advertising-link-error" role="alert" class="text-error">{@error}</p>

      <.table id="advertising-links" show_column_chooser={false} rows={@streams.links}>
        <:col :let={{_id, link}} key="column-0" label={gettext("Name")}>
          <span class="font-semibold">{link.name}</span>
        </:col>
        <:col :let={{_id, link}} key="column-1" label={gettext("Campaign")}>
          {link.campaign}
        </:col>
        <:col :let={{_id, link}} key="column-2" label={gettext("Advertising URL")}>
          <div class="flex min-w-0 flex-wrap items-center gap-2">
            <input
              id={"advertising-url-#{link.id}"}
              class="staff-input min-w-0 flex-1"
              readonly
              value={url(~p"/r/#{link.token}")}
              aria-label={gettext("Advertising URL")}
            />
            <.button
              variant="outline"
              id={"advertising-copy-#{link.id}"}
              type="button"
              phx-hook="CopyLink"
              data-url={url(~p"/r/#{link.token}")}
              data-status-id={"advertising-copy-status-#{link.id}"}
              data-copy-success={gettext("Link copied")}
              data-copy-failure={gettext("Could not copy link. Select the URL to copy it manually.")}
            >{gettext("Copy")}</.button>
          </div>
          <p
            id={"advertising-copy-status-#{link.id}"}
            role="status"
            aria-live="polite"
            class="text-sm"
          >
          </p>
        </:col>
        <:col :let={{_id, link}} key="column-3" label={gettext("Status")}>
          <.status_badge
            id={"advertising-status-#{link.id}"}
            tone={if link.enabled && is_nil(link.archived_at), do: :success, else: :muted}
            label={
              cond do
                link.archived_at -> gettext("Archived")
                link.enabled -> gettext("Enabled")
                true -> gettext("Disabled")
              end
            }
          />
        </:col>
        <:action :let={{_id, link}}>
          <div :if={is_nil(link.archived_at)} class="flex flex-wrap justify-end gap-2 xl:w-max">
            <.button
              variant="outline"
              id={"advertising-statistics-#{link.id}"}
              navigate={
                ~p"/staff/b/#{@current_branch}/statistics?#{%{tab: "sources", link_id: link.id}}"
              }
              class="staff-button-sm"
            >
              {gettext("View source statistics")}
            </.button>
            <.button
              variant="outline"
              id={"advertising-toggle-#{link.id}"}
              type="button"
              class="staff-button-sm"
              phx-click="toggle"
              phx-value-id={link.id}
              phx-value-enabled={to_string(!link.enabled)}
            >{if link.enabled, do: gettext("Disable"), else: gettext("Enable")}</.button>
            <.button
              variant="outline"
              id={"advertising-archive-#{link.id}"}
              type="button"
              class="staff-button-sm"
              phx-click="archive"
              phx-value-id={link.id}
              data-confirm={gettext("Archive this link?")}
            >{gettext("Archive")}</.button>
          </div>
        </:action>
      </.table>
      <.empty_state :if={@links_empty?} title={gettext("No advertising links yet")} />
      <nav
        :if={@has_more}
        data-slot="pagination"
        aria-label={gettext("Pagination")}
        class="flex justify-end"
      >
        <ul data-slot="pagination-content">
          <li data-slot="pagination-item">
            <.pagination_link
              id="advertising-load-more"
              event="load_more"
              label={gettext("Load more")}
            >
              {gettext("Load more")} <.icon name="hero-chevron-right" class="size-4 rotate-90" />
            </.pagination_link>
          </li>
        </ul>
      </nav>
    </div>
    """
  end
end
