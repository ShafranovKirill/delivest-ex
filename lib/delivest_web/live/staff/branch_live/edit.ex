defmodule DelivestWeb.Staff.BranchLive.Edit do
  use DelivestWeb, :live_view

  import DelivestWeb.Staff.SettingsComponents
  import DelivestWeb.Staff.FoundationComponents, only: [confirm_dialog: 1, status_badge: 1]

  alias Delivest.{Identity, Intake, LocalTime}
  alias Delivest.Identity.Branch
  alias Delivest.SiteSnapshot
  alias DelivestWeb.Staff.BranchLive.{BranchFormComponent, Sections, TimingComponent}
  alias DelivestWeb.Staff.BranchLive.IntakeControls

  def mount(%{"slug" => slug, "section" => "analytics"}, _session, socket) do
    staff = socket.assigns.current_staff

    if Delivest.Features.Settings.authorized?(staff) and
         Enum.any?(Identity.list_branch_for_staff(staff), &(&1.slug == slug)) do
      {:ok,
       push_navigate(socket,
         to: ~p"/staff/settings/features?#{%{branch: slug}}" <> "#settings-group-analytics"
       )}
    else
      {:ok,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> push_navigate(to: ~p"/staff/branches")}
    end
  end

  @impl true
  def mount(%{"slug" => slug, "section" => "ycart"}, _session, socket) do
    staff = socket.assigns.current_staff

    if Identity.can?(staff, "branches.read") and Identity.can?(staff, "integrations.read") and
         Enum.any?(Identity.list_branch_for_staff(staff), &(&1.slug == slug)) do
      {:ok, push_navigate(socket, to: ~p"/staff/b/#{slug}/integrations/ycart")}
    else
      {:ok,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> push_navigate(to: ~p"/staff/branches")}
    end
  end

  def mount(params, _session, socket) do
    with {:ok, branch} <- load(socket.assigns.live_action, params, socket.assigns.current_staff),
         {:ok, section} <- section(socket.assigns.live_action, params),
         true <-
           is_nil(section) or section.id != :analytics or
             Delivest.Features.Settings.authorized?(socket.assigns.current_staff) do
      socket =
        assign(socket,
          branch: branch,
          section: section,
          page_title: title(branch, section),
          settings_branches: Identity.list_branch_for_staff(socket.assigns.current_staff),
          can_edit_identity: Sections.profile_access?(socket.assigns.current_staff),
          topics:
            if(is_nil(branch.id),
              do: [],
              else: Sections.topics(socket.assigns.current_staff, branch)
            ),
          can_manage_intake:
            is_nil(section) and can_manage_intake?(socket.assigns.current_staff, branch.id),
          board_reset_open: false,
          delete_open: false,
          delete_name: "",
          delete_form: to_form(%{"name" => ""}, as: :confirmation)
        )

      socket =
        if socket.assigns.can_manage_intake do
          if connected?(socket), do: Intake.subscribe(branch.id)

          assign(socket,
            intake: Intake.status(branch.id),
            yandex_channel_path:
              IntakeControls.yandex_channel_path(socket.assigns.current_staff, branch)
          )
        else
          socket
        end

      socket =
        if match?(%{id: :preorders}, section) do
          if connected?(socket) do
            Intake.subscribe(branch.id)
            schedule_preorder_preview_refresh(branch)
          end

          refresh_preorder_preview(socket)
        else
          socket
        end

      if section && section.id == :snapshot do
        {:ok,
         socket
         |> allow_upload(:snapshot,
           accept: ~w(.zip),
           max_entries: 1,
           max_file_size: SiteSnapshot.max_archive(),
           auto_upload: true,
           progress: &handle_snapshot_progress/3
         )
         |> assign(snapshot_busy: false, snapshot_ready: false, snapshot_confirm_open: false)}
      else
        {:ok, socket}
      end
    else
      false ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Permission denied"))
         |> push_navigate(to: ~p"/staff/branches")}

      {:error, message, to} ->
        {:ok, socket |> put_flash(:error, message) |> push_navigate(to: to)}
    end
  end

  defp load(:new, _params, staff) do
    if Identity.can?(staff, "branches.read") and Identity.can?(staff, "branches.create"),
      do: {:ok, %Branch{}},
      else: {:error, gettext("You don't have permission to create branch."), ~p"/staff/branches"}
  end

  defp load(action, %{"slug" => slug} = params, staff) do
    with %Branch{} = branch <-
           Enum.find(Identity.list_branch_for_staff(staff), &(&1.slug == slug)),
         true <- allowed_section?(action, params["section"], staff),
         {:ok, branch} <- Identity.get_branch(branch.id, preload: [:info]) do
      {:ok, branch}
    else
      false ->
        {:error, gettext("You don't have permission to edit branches."), ~p"/staff/branches"}

      _ ->
        {:error, gettext("Branch not found."), ~p"/staff/branches"}
    end
  end

  defp allowed_section?(:edit, _, staff), do: Sections.overview_access?(staff)

  defp allowed_section?(:section, "timing", staff),
    do: Sections.profile_access?(staff) or Identity.can?(staff, "delivery.read")

  defp allowed_section?(:section, _, staff), do: Sections.profile_access?(staff)

  defp section(:new, _params), do: {:ok, Sections.describe(:general)}
  defp section(:edit, _params), do: {:ok, nil}

  defp section(:section, %{"slug" => slug, "section" => section}) do
    case Sections.fetch(section) do
      {:ok, section} -> {:ok, section}
      :error -> {:error, gettext("Page not found"), ~p"/staff/branches/#{slug}/edit"}
    end
  end

  defp title(%Branch{id: nil}, _section), do: gettext("Create branch")
  defp title(_branch, nil), do: gettext("Branch settings")
  defp title(_branch, section), do: section.title

  defp back(%Branch{id: nil}, _section), do: ~p"/staff/branches"
  defp back(_branch, nil), do: ~p"/staff/branches"
  defp back(branch, _section), do: ~p"/staff/branches/#{branch.slug}/edit"

  defp branch_address(%Branch{info: %{address: address, city: city}})
       when is_binary(address) and address != "" do
    if city in [nil, ""] or
         String.contains?(String.downcase(address), String.downcase(city)) do
      address
    else
      city <> ", " <> address
    end
  end

  defp branch_address(_branch), do: gettext("Address not specified")

  defp can_manage_intake?(staff, branch_id),
    do: Identity.authorize(staff, "orders.update", branch_id) == :ok

  defp can_delete?(%{branch: %Branch{id: id}, current_staff: staff, section: %{id: :general}})
       when not is_nil(id),
       do:
         Sections.profile_access?(staff) and
           Identity.authorize(staff, "branches.delete", id) == :ok

  defp can_delete?(_assigns), do: false

  defp assign_delete(socket, open?, name) do
    assign(socket,
      delete_open: open?,
      delete_name: name,
      delete_form: to_form(%{"name" => name}, as: :confirmation)
    )
  end

  @impl true
  def handle_event(event, params, socket)
      when event in ["intake_pause", "intake_load", "intake_resume"] do
    if socket.assigns.can_manage_intake,
      do: IntakeControls.change_intake(socket, event, params, socket.assigns.branch),
      else: {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
  end

  def handle_event(
        "request_board_reset",
        _params,
        %{assigns: %{section: %{id: :board}, can_edit_identity: true}} = socket
      ),
      do: {:noreply, assign(socket, board_reset_open: true)}

  def handle_event("request_board_reset", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_board_reset", _params, socket),
    do: {:noreply, assign(socket, board_reset_open: false)}

  def handle_event("reset_board_token", _params, socket) do
    if match?(%{id: :board}, socket.assigns.section) and socket.assigns.can_edit_identity do
      case Identity.reset_board_token(
             Identity.fresh_staff(socket.assigns.current_staff),
             socket.assigns.branch
           ) do
        {:ok, branch} ->
          {:noreply,
           socket
           |> assign(branch: branch, board_reset_open: false)
           |> put_flash(:info, gettext("New link created"))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
      end
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("open_delete", _params, socket) do
    if can_delete?(socket.assigns) do
      {:noreply, assign_delete(socket, true, "")}
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("validate_delete", %{"confirmation" => %{"name" => name}}, socket)
      when is_binary(name) do
    if can_delete?(socket.assigns) and socket.assigns.delete_open do
      {:noreply, assign_delete(socket, true, name)}
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("validate_delete", _params, socket),
    do: {:noreply, put_flash(socket, :error, gettext("Permission denied"))}

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign_delete(socket, false, "")}

  def handle_event("confirm_delete", %{"confirmation" => %{"name" => name}}, socket)
      when is_binary(name) do
    if can_delete?(socket.assigns) and socket.assigns.delete_open do
      case Identity.soft_delete_branch(
             Identity.fresh_staff(socket.assigns.current_staff),
             socket.assigns.branch,
             name
           ) do
        {:ok, _branch} ->
          {:noreply,
           socket
           |> assign_delete(false, "")
           |> put_flash(:info, gettext("Branch deleted successfully"))
           |> push_navigate(to: ~p"/staff/branches")}

        {:error, :confirmation_mismatch} ->
          {:noreply,
           socket
           |> assign_delete(true, name)
           |> put_flash(:error, gettext("The branch name does not match."))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to delete branch."))}

        {:error, _operation, _reason, _changes} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to delete branch."))}
      end
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("confirm_delete", _params, socket),
    do: {:noreply, put_flash(socket, :error, gettext("The branch name does not match."))}

  @impl true
  def handle_event("snapshot_validate", _params, socket), do: {:noreply, socket}

  def handle_event(
        "request_snapshot_import",
        _params,
        %{assigns: %{snapshot_ready: true, snapshot_busy: false}} = socket
      ),
      do: {:noreply, assign(socket, snapshot_confirm_open: true)}

  def handle_event("request_snapshot_import", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_snapshot_import", _params, socket),
    do: {:noreply, assign(socket, snapshot_confirm_open: false)}

  def handle_event(
        "confirm_snapshot_import",
        _params,
        %{assigns: %{snapshot_ready: true, snapshot_busy: false}} = socket
      ) do
    socket = assign(socket, snapshot_confirm_open: false)

    if Identity.authorize(
         Identity.fresh_staff(socket.assigns.current_staff),
         "branches.update",
         socket.assigns.branch.id
       ) == :ok do
      case consume_uploaded_entries(socket, :snapshot, fn %{path: path}, _entry ->
             {:ok, File.read!(path)}
           end) do
        [archive] ->
          owner = self()
          staff = Identity.fresh_staff(socket.assigns.current_staff)
          branch_id = socket.assigns.branch.id

          {:ok, pid} =
            Task.start(fn ->
              result =
                try do
                  SiteSnapshot.import(staff, branch_id, archive)
                rescue
                  _ -> {:error, :import_failed}
                catch
                  _, _ -> {:error, :import_failed}
                end

              send(owner, {:snapshot_result, result})
            end)

          {:noreply,
           socket
           |> assign(
             snapshot_busy: true,
             snapshot_ready: false,
             snapshot_ref: Process.monitor(pid)
           )}

        _ ->
          {:noreply, put_flash(socket, :error, gettext("Choose a ZIP archive."))}
      end
    else
      {:noreply, put_flash(socket, :error, gettext("Permission denied"))}
    end
  end

  def handle_event("confirm_snapshot_import", _params, socket), do: {:noreply, socket}

  defp handle_snapshot_progress(:snapshot, entry, socket) do
    {:noreply, assign(socket, snapshot_ready: entry.done?)}
  end

  @impl true
  def handle_info(event, socket) when event in [:role_updated, :staff_updated] do
    staff = socket.assigns.current_staff
    section = socket.assigns[:section]
    branch = socket.assigns.branch
    action = socket.assigns.live_action

    allowed? =
      case action do
        :new ->
          Identity.can?(staff, "branches.read") and Identity.can?(staff, "branches.create")

        _ ->
          Identity.has_branch_access?(staff, branch.id) and
            allowed_section?(action, section && Atom.to_string(section.id), staff)
      end

    if allowed? do
      {:noreply,
       assign(socket,
         settings_branches: Identity.list_branch_for_staff(staff),
         topics: if(branch.id, do: Sections.topics(staff, branch), else: []),
         can_edit_identity: Sections.profile_access?(staff),
         can_manage_intake: is_nil(section) and can_manage_intake?(staff, branch.id)
       )}
    else
      {:noreply,
       socket
       |> put_flash(:error, gettext("Permission denied"))
       |> push_navigate(to: ~p"/staff/branches")}
    end
  end

  def handle_info({:intake_changed, branch_id}, %{assigns: %{branch: %{id: branch_id}}} = socket) do
    {:noreply, assign(socket, :intake, Intake.status(branch_id))}
  end

  def handle_info({:intake_changed, _other_branch_id}, socket), do: {:noreply, socket}

  def handle_info(:refresh_preorder_preview, socket) do
    schedule_preorder_preview_refresh(socket.assigns.branch)
    {:noreply, refresh_preorder_preview(socket)}
  end

  def handle_info({:snapshot_result, result}, socket) do
    message =
      case result do
        {:ok, counts} ->
          gettext(
            "Created records: %{created}. Updated records: %{updated}.",
            counts
          )

        {:error, reason} ->
          snapshot_error(reason)
      end

    kind = if match?({:ok, _}, result), do: :info, else: :error
    {:noreply, socket |> assign(snapshot_busy: false) |> put_flash(kind, message)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{assigns: %{snapshot_ref: ref}} = socket) do
    socket = assign(socket, snapshot_ref: nil)

    if reason == :normal or !socket.assigns.snapshot_busy do
      {:noreply, socket}
    else
      {:noreply,
       socket |> assign(snapshot_busy: false) |> put_flash(:error, snapshot_error(:import_failed))}
    end
  end

  defp snapshot_upload_error(:too_large), do: gettext("The archive exceeds the size limit.")
  defp snapshot_upload_error(:not_accepted), do: gettext("Choose a ZIP archive.")
  defp snapshot_upload_error(_), do: gettext("The archive could not be uploaded.")

  defp snapshot_error(:different_build),
    do: gettext("The archive was created by another Delivest build.")

  defp snapshot_error(:invalid_archive), do: gettext("The archive is damaged or incomplete.")
  defp snapshot_error(:archive_too_large), do: gettext("The archive exceeds the size limit.")

  defp snapshot_error({:shared_catalog_conflict, type, id}),
    do: gettext("Catalog item %{type} (%{id}) is shared with another branch.", type: type, id: id)

  defp snapshot_error(:shared_catalog_conflict),
    do: gettext("The catalog contains items shared with another branch.")

  defp snapshot_error(:id_collision),
    do: gettext("The destination contains a conflicting catalog item.")

  defp snapshot_error(:forbidden),
    do: gettext("You do not have permission to import this archive.")

  defp snapshot_error(_), do: gettext("Import failed. Check the archive and try again.")

  defp board_url(%Branch{info: %{board_token: token}}) when is_binary(token),
    do: url(~p"/board/#{token}")

  defp board_url(_branch), do: nil

  def staff_back_item(assigns),
    do: %{path: back(assigns.branch, assigns.section), label: gettext("Back")}

  def staff_page_header(%{section: nil} = assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      navigation_label={gettext("Settings")}
    >
      <:actions :if={@can_edit_identity and !@branch.is_active}>
        <.status_badge id="branch-status" tone={:error} label={gettext("Branch is not active")} />
      </:actions>
    </.page_header>
    """
  end

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      compact={assigns[:compact_settings_header] || false}
      navigation_label={gettext("Settings")}
    >
      <:actions :if={is_nil(@branch.id)}>
        <.button
          variant="primary"
          id="branch-save"
          type="submit"
          form="branch-form"
          data-staff-save="create"
          phx-disable-with={gettext("Saving...")}
        >{gettext("Save")}</.button>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(%{section: nil} = assigns) do
    ~H"""
    <DelivestWeb.Staff.SubsectionNavigation.content_layout
      id="branch-content-navigation"
      label={gettext("Branch sections")}
      entries={
        for {_title, entries} <- @topics,
            entry <- entries,
            do: %{id: "content-nav-#{entry.id}", label: entry.title, path: entry.path, active: false}
      }
    >
      <div class="space-y-6">
        <section
          :for={{{title, entries}, index} <- Enum.with_index(@topics)}
          id={"branch-topic-#{index}"}
        >
          <h2 tabindex="-1" class="mb-3 text-lg font-semibold">{title}</h2>
          <.settings_cards>
            <.settings_card
              :for={entry <- entries}
              id={entry.id}
              navigate={entry.path}
              icon={entry.icon}
              title={entry.title}
              description={entry.description}
            />
          </.settings_cards>
        </section>
        <.empty_state
          :if={@topics == [] and not @can_manage_intake}
          title={gettext("No branch settings available")}
        />
        <section :if={@can_manage_intake} aria-labelledby="branch-shift-title">
          <h2 id="branch-shift-title" class="mb-3 text-lg font-semibold">
            {gettext("Current shift")}
          </h2>
          <.settings_cards>
            <.settings_card
              id="intake-menu"
              on_click={JS.dispatch("delivest:show-intake", to: "#intake-dialog")}
              dialog_id="intake-dialog"
              icon="hero-adjustments-horizontal"
              title={gettext("Order intake")}
              description={
                gettext("Pause new orders or add preparation time when the branch is busy.")
              }
            />
          </.settings_cards>
        </section>
        <IntakeControls.dialog
          :if={@can_manage_intake}
          branch={@branch}
          yandex_channel_path={@yandex_channel_path}
          intake={@intake}
          branch_id={@branch.id}
          branches={Enum.reject(@settings_branches, &(&1.id == @branch.id))}
        />
      </div>
    </DelivestWeb.Staff.SubsectionNavigation.content_layout>
    """
  end

  def render(%{section: %{id: :snapshot}} = assigns) do
    ~H"""
    <div class="space-y-6">
      <section class="space-y-5 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6">
        <p class="text-sm text-base-content/70">
          {gettext(
            "Transfer this branch's storefront settings, catalog and images between sites running the same build. The storefront appearance is shared across the destination site."
          )}
        </p>
        <.button
          variant="outline"
          id="snapshot-export"
          href={~p"/staff/b/#{@branch.slug}/site-snapshot"}
        >
          {gettext("Download site snapshot")}
        </.button>
        <.form
          for={to_form(%{}, as: :snapshot)}
          id="snapshot-import-form"
          phx-change="snapshot_validate"
          class="space-y-3"
        >
          <label for={@uploads.snapshot.ref} class="block text-sm font-semibold">
            {gettext("Load site snapshot")}
          </label>
          <.live_file_input
            upload={@uploads.snapshot}
            disabled={@snapshot_busy}
            class="staff-file-input w-full"
          />
          <div :for={entry <- @uploads.snapshot.entries} class="space-y-1">
            <p class="text-xs text-base-content/60">{entry.client_name} · {entry.progress}%</p>
            <progress
              max="100"
              value={entry.progress}
              aria-label={gettext("Upload progress")}
              class="staff-progress h-2 w-full"
            ></progress>
          </div>
          <p class="text-xs text-base-content/60">{gettext("ZIP archive, up to 100 MB.")}</p>
          <p :if={@snapshot_busy} id="snapshot-importing" class="text-sm text-base-content/70">
            {gettext("Importing…")}
          </p>
          <p :for={error <- upload_errors(@uploads.snapshot)} class="text-sm text-error">
            {snapshot_upload_error(error)}
          </p>
        </.form>
        <p
          id="snapshot-target"
          class="branch-confirmation-identity whitespace-pre-line text-sm text-base-content/70"
        >
          {gettext("Import target: %{branch}", branch: @branch.name)}
          {"\n" <> branch_address(@branch)}
        </p>
        <.button
          :if={@snapshot_ready}
          variant="danger"
          id="snapshot-import-confirm"
          type="button"
          phx-click="request_snapshot_import"
          disabled={@snapshot_busy}
        >
          {gettext("Import")}
        </.button>
      </section>
      <.confirm_dialog
        :if={@snapshot_confirm_open}
        id="branch-snapshot-dialog"
        title={gettext("Load site snapshot")}
        message={
          gettext("Replace storefront data in %{branch}?", branch: @branch.name) <>
            "\n\n" <> branch_address(@branch)
        }
        action={gettext("Import")}
        stay_event="cancel_snapshot_import"
        action_event="confirm_snapshot_import"
      />
    </div>
    """
  end

  def render(%{section: %{id: :board}} = assigns) do
    assigns = assign(assigns, url: board_url(assigns.branch))

    ~H"""
    <div class="space-y-6">
      <section class="space-y-4 rounded-box border border-base-300 bg-base-100 p-5 sm:p-6">
        <p class="text-sm text-base-content/60">
          {gettext(
            "Open the link on the screen in the hall, no sign-in is needed. Pickup and hall orders only, the number stays in «Ready» until the order is handed over or cancelled."
          )}
        </p>

        <div :if={@url} class="flex flex-wrap items-center gap-2">
          <div class="min-w-0 flex-1 [&>fieldset]:m-0">
            <.input
              id="board-url"
              name="board-url"
              type="text"
              readonly
              value={@url}
              aria-label={gettext("Board link")}
              class="staff-input w-full font-mono text-sm"
            />
          </div>
          <.button
            id="board-copy-link"
            type="button"
            phx-hook="CopyLink"
            data-url={@url}
            data-status-id="board-copy-status"
            data-copy-success={gettext("Link copied")}
            data-copy-failure={gettext("Could not copy link. Select the URL to copy it manually.")}
          >{gettext("Copy")}</.button>
          <.button href={@url} target="_blank" aria-label={gettext("Open board")}>
            <.icon name="hero-arrow-top-right-on-square" class="size-4" />
          </.button>
        </div>
        <p :if={@url} id="board-copy-status" role="status" class="text-sm text-base-content/70"></p>

        <.button
          variant="primary"
          id="board-reset"
          type="button"
          phx-click={if @url, do: "request_board_reset", else: "reset_board_token"}
        >
          {if @url, do: gettext("New link"), else: gettext("Create link")}
        </.button>
      </section>
      <.confirm_dialog
        :if={@board_reset_open}
        id="board-reset-dialog"
        title={gettext("New link")}
        message={
          gettext("The old link stops working. Continue?") <>
            "\n\n" <> @branch.name <> "\n" <> branch_address(@branch)
        }
        action={gettext("New link")}
        stay_event="cancel_board_reset"
        action_event="reset_board_token"
      />
    </div>
    """
  end

  def render(%{section: %{id: :timing}} = assigns) do
    ~H"""
    <.live_component
      module={TimingComponent}
      id={@branch.id}
      branch={@branch}
      current_staff={@current_staff}
    />
    """
  end

  def render(assigns) do
    ~H"""
    <DelivestWeb.Staff.SubsectionNavigation.content_layout
      id="branch-content-navigation"
      label={gettext("Branch sections")}
      entries={
        for {_title, entries} <- @topics,
            entry <- entries,
            do: %{
              id: "content-nav-#{entry.id}",
              label: entry.title,
              path: entry.path,
              active:
                @section && String.ends_with?(URI.parse(entry.path).path || "", "/#{@section.id}")
            }
      }
    >
      <div class="space-y-6">
        <.live_component
          module={BranchFormComponent}
          id={@branch.id || :new}
          action={@live_action}
          branch={@branch}
          section={@section}
          intake={assigns[:intake]}
          preorder_preview_at={assigns[:preorder_preview_at]}
          current_staff={@current_staff}
        />

        <section
          :if={can_delete?(assigns)}
          id="branch-delete-section"
          class="rounded-box border border-base-300 bg-base-100 p-5 sm:p-6"
        >
          <button
            id="branch-delete-open"
            type="button"
            phx-click={if @delete_open, do: "cancel_delete", else: "open_delete"}
            aria-expanded={to_string(@delete_open)}
            aria-controls="branch-delete-form"
            class="flex w-full items-center justify-between text-left text-sm font-medium text-base-content/70 hover:text-error"
          >
            {gettext("Branch deletion")}
            <.icon
              name={if @delete_open, do: "hero-chevron-up", else: "hero-chevron-down"}
              class="size-4"
            />
          </button>
          <.form
            :if={@delete_open}
            for={@delete_form}
            id="branch-delete-form"
            phx-change="validate_delete"
            data-staff-dirty
            phx-submit="confirm_delete"
            class="mt-4 space-y-4"
          >
            <p class="text-sm text-base-content/70">
              {gettext("Deleting the branch removes it from staff access and hides it from the app.")}
            </p>
            <p class="branch-confirmation-identity whitespace-pre-line text-sm">
              {gettext("Enter the exact branch name to confirm deletion: %{name}", name: @branch.name)}
              {"\n" <> branch_address(@branch)}
            </p>
            <.input
              field={@delete_form[:name]}
              type="text"
              id="branch-delete-name"
              label={gettext("Branch name")}
              autocomplete="off"
            />
            <div class="flex flex-wrap gap-2">
              <.button type="button" phx-click="cancel_delete" variant="outline">
                {gettext("Cancel")}
              </.button>
              <.button
                id="branch-delete-confirm"
                type="submit"
                disabled={@delete_name != @branch.name}
                variant="danger"
              >
                {gettext("Delete branch")}
              </.button>
            </div>
          </.form>
        </section>
      </div>
    </DelivestWeb.Staff.SubsectionNavigation.content_layout>
    """
  end

  defp schedule_preorder_preview_refresh(branch) do
    now_ms = System.os_time(:millisecond)
    ms_into_minute = Integer.mod(now_ms, 60_000)
    after_boundary = 60_000 - Integer.mod(ms_into_minute - 1_000, 60_000)
    next_boundary = 60_000 - ms_into_minute
    zone = LocalTime.timezone(branch.info)

    # The first second after the minute boundary advances the earliest slot when
    # preparation is counted from now. The date range changes right at local midnight.
    delay =
      if next_boundary < after_boundary and
           local_date(now_ms, zone) != local_date(now_ms + next_boundary, zone),
         do: next_boundary,
         else: after_boundary

    Process.send_after(self(), :refresh_preorder_preview, delay)
  end

  defp local_date(ms, zone),
    do:
      ms |> DateTime.from_unix!(:millisecond) |> DateTime.shift_zone!(zone) |> DateTime.to_date()

  defp refresh_preorder_preview(socket) do
    now = DateTime.utc_now(:second)

    assign(socket,
      intake: Intake.status(socket.assigns.branch.id, now),
      preorder_preview_at: now
    )
  end
end
