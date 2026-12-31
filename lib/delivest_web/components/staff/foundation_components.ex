defmodule DelivestWeb.Staff.FoundationComponents do
  @moduledoc "Reusable content components for the staff foundation gallery and future page migrations."
  use DelivestWeb, :html

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :scope, :string, default: nil
  slot :primary
  slot :secondary

  def workspace_header(assigns) do
    ~H"""
    <header id={@id} class="foundation-page-header flex flex-wrap items-start justify-between gap-4">
      <div class="min-w-0">
        <p :if={@scope} class="text-sm text-base-content/70">{@scope}</p>
        <h2 class="text-2xl font-semibold leading-tight break-words">{@title}</h2>
        <p :if={@description} class="mt-1 text-sm text-base-content/70">{@description}</p>
      </div>
      <div class="flex flex-wrap items-center gap-2">
        <span :for={action <- @secondary}>{render_slot(action)}</span>
        <span :for={action <- @primary}>{render_slot(action)}</span>
      </div>
    </header>
    """
  end

  attr :id, :string, required: true
  attr :items, :list, required: true
  attr :active, :string, required: true

  def section_nav(assigns) do
    ~H"""
    <nav
      id={@id}
      aria-label={gettext("Page sections")}
      class="foundation-section-nav staff-tabs staff-tabs-box max-w-full flex-nowrap overflow-x-auto whitespace-nowrap"
    >
      <.link
        :for={item <- @items}
        id={item[:link_id]}
        patch={item.path}
        aria-current={@active == item.id && "page"}
        class={[
          "staff-tab shrink-0",
          @active == item.id && "staff-tab-active"
        ]}
      >{item.label}</.link>
    </nav>
    """
  end

  attr :id, :string, required: true
  attr :form_id, :string, default: nil
  attr :query, :string, default: ""
  attr :query_name, :string, default: "q"
  attr :query_input_id, :string, default: nil
  attr :query_placeholder, :string, default: nil
  attr :reset_path, :string, required: true
  attr :event, :any, default: "filter"
  attr :target, :any, default: nil
  attr :active, :boolean, default: false
  attr :compact, :boolean, default: false
  attr :history_filters, :map, default: %{}
  slot :filter

  def filter_bar(assigns) do
    ~H"""
    <div
      id={@id}
      class={["flex min-w-0 flex-wrap items-end gap-3", @compact && "staff-compact-filter"]}
    >
      <form
        id={@form_id || "#{@id}-form"}
        phx-hook="StaffFilterHistory"
        data-history-filters={Jason.encode!(@history_filters)}
        phx-change={@event}
        phx-submit={@event}
        phx-target={@target}
        role="search"
        class={
          if(@compact,
            do: "flex min-w-0 flex-1 flex-wrap items-center gap-2",
            else: "flex min-w-56 flex-1 flex-wrap items-end gap-3"
          )
        }
      >
        <div class={if(@compact, do: "min-w-36 flex-1", else: "min-w-56 flex-1")}>
          <label
            for={@query_input_id || "#{@id}-query"}
            class={if(@compact, do: "sr-only", else: "block text-sm font-medium")}
          >{gettext("Search")}</label>
          <.search_group>
            <input
              id={@query_input_id || "#{@id}-query"}
              type="search"
              name={@query_name}
              data-filter-query
              value={@query}
              placeholder={@query_placeholder}
              phx-debounce="350"
              class={
                if(@compact,
                  do: "staff-input staff-input-sm w-full",
                  else: "staff-input w-full"
                )
              }
            />
          </.search_group>
        </div>
        {render_slot(@filter)}
        <.button
          :if={not @compact}
          variant="outline"
          type="submit"
        >{gettext("Apply")}</.button>
      </form>
      <.button
        :if={@active or @query != ""}
        variant="outline"
        patch={@reset_path}
        class={@compact && "staff-button-sm"}
      >{gettext("Reset")}</.button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :columns, :list, required: true
  attr :staff_id, :string, default: nil
  attr :list_id, :string, default: nil
  attr :selected, :any, default: MapSet.new()
  attr :select_event, :any, default: "select"
  attr :target, :any, default: nil
  attr :row_id, :any, default: nil
  attr :row_label, :any, default: nil
  attr :reset_path, :string, default: nil
  attr :sort_path, :any, default: nil
  attr :page_path, :any, default: nil
  attr :per_page_path, :any, default: nil
  attr :page, :integer, default: 1
  attr :pages, :integer, default: 1
  attr :per_page, :integer, default: 20
  attr :total, :integer, default: nil
  attr :empty_kind, :atom, default: :empty

  slot :cell do
    attr :key, :string, required: true
  end

  slot :action

  def data_table(assigns) do
    assigns =
      assign(assigns, :row_id, assigns.row_id || fn row -> "#{assigns.id}-row-#{row.id}" end)

    ~H"""
    <section id={@id} class="space-y-3">
      <.table
        id={"#{@id}-rows"}
        variant={:foundation}
        staff_id={@staff_id}
        list_id={@list_id}
        rows={@rows}
        selected={@selected}
        select_event={@select_event}
        target={@target}
        row_id={@row_id}
        row_label={@row_label}
        sort_path={@sort_path}
      >
        <:col
          :let={row}
          :for={column <- @columns}
          key={column.key}
          label={column.label}
          sort={if(column.sortable, do: column.key, else: nil)}
          numeric={column.numeric}
          secondary={column.secondary}
          field={column.field}
        >
          <%= if custom = Enum.find(@cell, &(&1.key == column.key)) do %>
            {render_slot(custom, row)}
          <% else %>
            <.link :if={Map.get(column, :link, false) and Map.get(row, :path)} navigate={row.path}>{Map.get(
              row,
              column.field
            )}</.link>
            <span :if={not Map.get(column, :link, false) or is_nil(Map.get(row, :path))}>{Map.get(
              row,
              column.field
            )}</span>
          <% end %>
        </:col>
        <:action :let={row} :for={action <- @action}>{render_slot(action, row)}</:action>
      </.table>
      <.empty_state
        :if={@rows == []}
        title={
          if(@empty_kind == :no_results,
            do: gettext("Nothing found"),
            else: gettext("No records yet")
          )
        }
      >
        <.link :if={@empty_kind == :no_results and @reset_path} patch={@reset_path}>{gettext(
          "Reset filters"
        )}</.link>
      </.empty_state>
      <nav
        :if={@page_path && @pages > 1}
        aria-label={gettext("Pagination")}
        class="flex items-center justify-end gap-2"
      >
        <.button
          :if={@page > 1}
          variant="outline"
          patch={@page_path.(@page - 1)}
        >{gettext("Previous")}</.button>
        <span>{@page} / {@pages}</span>
        <.button
          :if={@page < @pages}
          variant="outline"
          patch={@page_path.(@page + 1)}
        >{gettext("Next")}</.button>
      </nav>
      <p class="text-xs text-base-content/70">
        {gettext("%{count} rows on this page · %{per_page} per page",
          count: length(@rows),
          per_page: @per_page
        )}
      </p>
      <nav
        :if={@per_page_path && DelivestWeb.Staff.PaginationPolicy.show?(@total, @per_page, @page)}
        aria-label={gettext("Page size")}
        class="flex gap-2"
      >
        <.button
          :for={size <- DelivestWeb.Staff.PaginationPolicy.sizes()}
          variant="outline"
          patch={@per_page_path.(size)}
          aria-current={@per_page == size && "page"}
        >{size}</.button>
      </nav>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :count, :integer, required: true
  attr :clear_event, :any, default: nil
  attr :target, :any, default: nil
  slot :inner_block

  def bulk_action_bar(assigns) do
    ~H"""
    <div
      :if={@count > 0}
      id={@id}
      class="sticky bottom-4 z-20 mx-auto flex w-fit max-w-full flex-wrap items-center justify-center gap-3 rounded-box border border-base-300 bg-base-100 p-3 shadow-lg"
    >
      <strong role="status">{gettext("Selected %{count} on this page", count: @count)}</strong>
      {render_slot(@inner_block)}
      <.button
        :if={@clear_event}
        variant="outline"
        id={"#{@id}-clear"}
        type="button"
        phx-click={@clear_event}
        phx-target={@target}
        class="staff-button-sm"
      >{gettext("Clear selection")}</.button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :page_size_id, :string, default: nil
  attr :count_label, :string, required: true
  attr :page, :map, required: true
  attr :path_fn, :any, required: true

  def pagination_footer(assigns) do
    page = assigns.page

    assigns =
      assign(assigns, :meta, %Flop.Meta{
        current_page: page.page,
        page_size: page.page_size,
        total_pages: page.pages,
        total_count: page.total
      })

    ~H"""
    <div id={@id}>
      <p class="text-sm text-base-content/70">{@count_label}</p>
      <.pagination
        id={@page_size_id || "#{@id}-page-size"}
        meta={@meta}
        path_fn={@path_fn}
        page_sizes={DelivestWeb.Staff.PaginationPolicy.sizes()}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :layout, :string, default: "default", values: ~w(default settings)
  slot :inner_block, required: true

  def form_section(assigns) do
    ~H"""
    <section
      id={@id}
      class={[
        "foundation-form-section",
        @layout == "settings" && "foundation-form-section-settings",
        @layout == "default" && "border-t border-base-300 py-6"
      ]}
    >
      <h2 class="text-lg font-semibold">{@title}</h2>
      <p :if={@description} class="text-sm text-base-content/70">{@description}</p>
      <div class={if(@layout == "settings", do: "foundation-settings-rows", else: "mt-4 space-y-4")}>
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  @doc "A compact settings row. The control slot receives the description ID for aria-describedby."
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :description, :string, default: nil
  attr :control_id, :string, default: nil
  attr :variant, :string, default: "field", values: ~w(field switch select composite readonly)
  slot :control, required: true
  slot :status

  def setting_row(assigns) do
    assigns =
      assign(
        assigns,
        :described_by,
        Enum.join(
          Enum.reject(
            [
              assigns.description && "#{assigns.id}-description",
              assigns.status != [] && "#{assigns.id}-status"
            ],
            &(&1 in [nil, false])
          ),
          " "
        )
      )

    ~H"""
    <div id={@id} class="foundation-setting-row" data-variant={@variant}>
      <div class="foundation-setting-copy">
        <label
          :if={@control_id && @variant != "readonly"}
          id={"#{@id}-label"}
          for={@control_id}
          class="foundation-setting-label"
        >
          {@label}
        </label>
        <span
          :if={!@control_id || @variant == "readonly"}
          id={"#{@id}-label"}
          class="foundation-setting-label"
        >{@label}</span>
        <p :if={@description} id={"#{@id}-description"} class="foundation-setting-description">
          {@description}
        </p>
        <div :if={@status != []} id={"#{@id}-status"} class="foundation-setting-status">
          {render_slot(@status)}
        </div>
      </div>
      <div class="foundation-setting-control">{render_slot(@control, @described_by)}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :patch, :string, default: nil
  attr :navigate, :string, default: nil
  attr :save_action, :string, default: nil
  attr :save_label, :string, default: nil
  attr :cancel_label, :string, default: nil
  attr :readonly, :boolean, default: false
  attr :busy, :boolean, default: false
  attr :target, :any, default: nil
  slot :leading

  @doc """
  Standard editor footer. Put a secondary action in `:leading` to keep it on
  the same row as Cancel and Save, while preserving the form's submit target.

      <.editor_actions id="document-actions" patch={@back_path}>
        <:leading><.button type="button" variant="outline" phx-click="reset">Restore</.button></:leading>
      </.editor_actions>
  """
  def editor_actions(assigns) do
    ~H"""
    <div
      id={@id}
      class="flex shrink-0 flex-wrap items-center gap-3 border-t border-base-200 bg-base-100 p-6"
    >
      {render_slot(@leading)}
      <div class="ml-auto flex flex-wrap items-center gap-3">
        <.button patch={@patch} navigate={@navigate} variant="outline" type="button">
          {@cancel_label || gettext("Cancel")}
        </.button>
        <.button
          :if={!@readonly}
          type="submit"
          variant="primary"
          busy={@busy}
          data-staff-save={@save_action}
          phx-target={@target}
          phx-disable-with={gettext("Saving...")}
        >{@save_label || gettext("Save")}</.button>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :state, :any, required: true
  attr :cancel_event, :any, default: "cancel"
  attr :target, :any, default: nil
  slot :recovery

  def form_actions(assigns) do
    ~H"""
    <div id={@id} class="flex flex-wrap items-center gap-2 border-t border-base-300 py-4">
      <.button
        type="submit"
        variant="primary"
        busy={@state.status == :pending}
        phx-target={@target}
        phx-disable-with={gettext("Saving...")}
        disabled={
          not DelivestWeb.Staff.Foundation.FormState.dirty?(@state) or
            not @state.writable? or @state.status in [:pending, :conflict]
        }
      >{gettext("Save changes")}</.button>
      <.button
        type="button"
        phx-click={@cancel_event}
        phx-target={@target}
        variant="outline"
        disabled={@state.status == :pending}
      >{gettext("Cancel changes")}</.button>
      <span :if={@state.status == :pending} role="status">{gettext("Saving…")}</span>
      <span :if={@state.status == :success} role="status">{gettext("Saved")}</span>
      <span :if={@state.status == :error} role="alert">{gettext(
        "Could not save. Review the error and retry."
      )}</span>
      <span :if={@state.status == :conflict} role="alert">{gettext(
        "Changes conflict. Review the latest data before retrying."
      )}</span>
      <span :if={not @state.writable?} role="status">{gettext("View only")}</span>
      <div :if={@state.status == :conflict and @recovery != []} class="flex gap-2">
        {render_slot(@recovery)}
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :errors, :map, required: true
  attr :form_name, :string, default: nil

  def error_summary(assigns) do
    ~H"""
    <div :if={map_size(@errors) > 0} id={@id} role="alert" class="staff-alert staff-alert-error">
      <p>{gettext("Check these fields:")}</p>
      <ul>
        <li :for={{field, message} <- @errors}>
          <a href={"##{if @form_name, do: "#{@form_name}_#{field}", else: field}"}>{message}</a>
        </li>
      </ul>
    </div>
    """
  end

  @doc "Translated field errors for the shared summary; nested embeds keep their input path."
  def changeset_errors(%Ecto.Changeset{action: nil}), do: %{}

  def changeset_errors(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&DelivestWeb.CoreComponents.translate_error/1)
    |> flatten_errors([], %{})
  end

  def changeset_errors(_), do: %{}

  defp flatten_errors(errors, path, acc) when is_map(errors) do
    Enum.reduce(errors, acc, fn {field, value}, acc ->
      flatten_errors(value, path ++ [to_string(field)], acc)
    end)
  end

  defp flatten_errors(errors, path, acc) when is_list(errors) do
    if Enum.all?(errors, &is_binary/1) do
      Map.put(acc, Enum.join(path, "_"), Enum.join(errors, ", "))
    else
      errors
      |> Enum.with_index()
      |> Enum.reduce(acc, fn {value, index}, acc ->
        flatten_errors(value, path ++ [to_string(index)], acc)
      end)
    end
  end

  defp flatten_errors(_errors, _path, acc), do: acc

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :tone, :atom, default: :neutral
  attr :class, :any, default: nil

  def status_badge(assigns) do
    ~H"""
    <span
      id={@id}
      data-slot="badge"
      class={[
        "staff-badge",
        @tone == :success && "staff-badge-success",
        @tone == :info && "staff-badge-info",
        @tone == :warning && "staff-badge-warning",
        @tone == :error && "staff-badge-error",
        @tone == :muted && "staff-badge-ghost text-base-content/60",
        @class
      ]}
    >{@label}</span>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :scope, :string, required: true
  attr :configured, :boolean, required: true
  attr :desired, :boolean, required: true
  attr :effective, :boolean, required: true
  attr :dependencies, :list, default: []
  attr :issues, :list, default: []
  attr :obligations, :list, default: []
  attr :capabilities, :list, default: []
  attr :connection_status, :atom, default: :unknown
  attr :connection_summary, :string, default: nil
  slot :action

  def integration_card(assigns) do
    ~H"""
    <article id={@id} class="rounded-box border border-base-300 bg-base-100 p-5 space-y-2">
      <h2 class="text-lg font-semibold">{@title}</h2>
      <p class="text-sm">{@scope}</p>
      <dl class="grid grid-cols-2 gap-2 text-sm">
        <dt>{gettext("Configured")}</dt><dd>{yes_no(@configured)}</dd>
        <dt>{gettext("Desired")}</dt><dd>{yes_no(@desired)}</dd>
        <dt>{gettext("Effective")}</dt><dd>
          <.status_badge
            id={"#{@id}-effective"}
            label={yes_no(@effective)}
            tone={if @effective, do: :success, else: :warning}
          />
        </dd>
        <dt>{gettext("Connection")}</dt><dd>
          <.status_badge
            id={"#{@id}-connection"}
            label={connection_label(@connection_status)}
            tone={connection_tone(@connection_status)}
          />
        </dd>
      </dl>
      <p :if={@connection_summary} class="text-sm">{@connection_summary}</p>
      <div :if={@capabilities != []}>
        <h3 class="text-sm font-semibold">{gettext("Capabilities")}</h3>
        <ul class="space-y-1 text-sm">
          <li :for={capability <- @capabilities}>
            {capability.label}: {capability.state}
          </li>
        </ul>
      </div>
      <p>{gettext("Dependencies")}: {list_text(@dependencies)}</p>
      <p>{gettext("Issues")}: {list_text(@issues)}</p>
      <p>{gettext("Obligations")}: {list_text(@obligations)}</p>
      <div :if={@action != []} class="flex flex-wrap gap-2">{render_slot(@action)}</div>
    </article>
    """
  end

  defp yes_no(true), do: gettext("Yes")
  defp yes_no(false), do: gettext("No")
  defp connection_label(:unknown), do: gettext("Unknown")
  defp connection_label(:checking), do: gettext("Checking")
  defp connection_label(:ok), do: gettext("Connected")
  defp connection_label(:error), do: gettext("Connection error")
  defp connection_label(:stale), do: gettext("Check is stale")
  defp connection_tone(:ok), do: :success
  defp connection_tone(:error), do: :error
  defp connection_tone(_), do: :warning
  defp list_text([]), do: gettext("None")
  defp list_text(items), do: Enum.join(items, ", ")

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :message, :string, required: true
  attr :action, :string, required: true
  attr :cancel, :string, default: nil
  attr :role, :string, default: "dialog", values: ~w(dialog alertdialog)
  attr :danger, :boolean, default: true
  attr :pending, :boolean, default: false
  attr :stay_event, :string, default: "stay"
  attr :action_event, :string, default: "discard"
  attr :target, :any, default: nil

  def confirm_dialog(assigns) do
    ~H"""
    <DelivestWeb.Staff.Confirmation.dialog
      id={@id}
      role={@role}
      title={@title}
      message={@message}
      action={@action}
      cancel={@cancel}
      danger={@danger}
      pending={@pending}
      stay_event={@stay_event}
      action_event={@action_event}
      target={@target}
    />
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :dirty, :boolean, default: false
  attr :close_event, :string, default: "close_panel"
  attr :target, :any, default: nil
  slot :inner_block, required: true
  slot :actions

  def side_panel(assigns) do
    ~H"""
    <dialog
      id={@id}
      role="dialog"
      aria-modal="true"
      aria-label={@title}
      phx-hook="FoundationDialog"
      phx-mounted={JS.ignore_attributes("open")}
      data-dirty={to_string(@dirty)}
      class="staff-side-panel fixed inset-y-0 right-0 ml-auto h-dvh max-h-dvh w-full max-w-lg flex-col border-l border-base-300 bg-base-100 shadow-xl open:flex"
    >
      <header class="flex items-center justify-between border-b border-base-300 p-4">
        <h2 class="text-lg font-semibold">{@title}</h2><.button
          variant="icon"
          type="button"
          data-dialog-dismiss
          autofocus
          phx-click={if @dirty, do: "request_close", else: @close_event}
          phx-target={@target}
          aria-label={gettext("Close panel")}
        >×</.button>
      </header>
      <div class="flex-1 overflow-y-auto p-4">{render_slot(@inner_block)}</div>
      <footer class="border-t border-base-300 p-4">{render_slot(@actions)}</footer>
    </dialog>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :kind, :atom, required: true

  def state_notice(assigns) do
    ~H"""
    <div
      id={@id}
      role={if @kind == :error, do: "alert", else: "status"}
      class={[
        "rounded-box border p-6 text-center",
        @kind == :error && "staff-alert staff-alert-error border-error",
        @kind == :loading &&
          "flex items-center justify-center gap-2 border-base-300 bg-base-200 text-base-content/70",
        @kind not in [:error, :loading] && "border-base-300"
      ]}
    >
      <%= if @kind == :loading do %>
        <span class="sr-only">{@title}</span>
        <div class="w-full space-y-3">
          <.skeleton class="h-4 w-2/5 bg-base-300" />
          <.skeleton :for={_ <- 1..3} class="h-8 w-full bg-base-300" />
        </div>
      <% else %>
        {@title}
      <% end %>
    </div>
    """
  end

  @doc "Column display only. Preferences are per employee and list in browser storage; URL filters stay server owned."
  attr :id, :string, required: true
  attr :staff_id, :string, required: true
  attr :list_id, :string, required: true
  attr :table_id, :string, required: true
  attr :columns, :list, required: true

  def column_chooser(assigns) do
    ~H"""
    <fieldset
      id={@id}
      phx-hook="FoundationColumns"
      phx-update="ignore"
      data-staff-id={@staff_id}
      data-list-id={@list_id}
      data-table-id={@table_id}
      class="flex flex-wrap gap-3 text-sm"
    >
      <legend class="font-medium">{gettext("Visible columns")}</legend>
      <label :for={column <- @columns} class="flex items-center gap-1">
        <input
          type="checkbox"
          data-column={column.key}
          checked={!column.secondary}
          disabled={Map.get(column, :required, false)}
        />{column.label}
      </label>
    </fieldset>
    """
  end

  @doc "Only pass server-authorized destinations in `options`; this component never grants access."
  attr :id, :string, required: true
  attr :scope, :string, required: true
  attr :options, :list, required: true
  attr :query, :string, default: ""
  attr :search_event, :any, default: "scope_search"
  attr :target, :any, default: nil

  def scope_switcher(assigns) do
    ~H"""
    <div id={@id} class="flex flex-wrap items-center gap-2" aria-label={gettext("Data scope")}>
      <span class="text-sm">{gettext("Scope")}: {@scope}</span>
      <details>
        <%!-- admin-ui-guard: specialized native details summary preserves scope disclosure semantics. --%>
        <summary class="staff-button staff-button-outline">{gettext("Switch scope")}</summary>
        <div class="rounded-box border border-base-300 bg-base-100 p-2 shadow-lg">
          <form
            id={"#{@id}-search-form"}
            phx-change={@search_event}
            phx-submit={@search_event}
            phx-target={@target}
          >
            <label for={"#{@id}-query"} class="sr-only">{gettext("Search available branches")}</label>
            <.search_group>
              <input
                id={"#{@id}-query"}
                type="search"
                name="q"
                value={@query}
                phx-debounce="300"
                class="staff-input w-full"
              />
            </.search_group>
          </form>
          <ul>
            <li :for={option <- @options}>
              <.link patch={option.path} aria-current={option.label == @scope && "page"}>{option.label}</.link>
            </li>
          </ul>
          <p :if={@options == []} role="status">{gettext("No available branches found")}</p>
        </div>
      </details>
    </div>
    """
  end

  @doc "The caller provides desired/effective state computed by the domain gateway."
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :desired, :boolean, required: true
  attr :effective, :boolean, required: true
  attr :reason, :string, default: nil
  slot :action

  def feature_card(assigns) do
    ~H"""
    <article id={@id} class="rounded-box border border-base-300 bg-base-100 p-4">
      <h2 class="font-semibold">{@title}</h2>
      <p>{gettext("Desired")}: {yes_no(@desired)} · {gettext("Effective")}: {yes_no(@effective)}</p>
      <p :if={@reason} role="status">{@reason}</p>
      {render_slot(@action)}
    </article>
    """
  end

  @doc "Subject field adapter: validation and persistence belong to the existing changeset."
  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :kind, :atom, required: true

  def domain_field(assigns) do
    ~H"""
    <.input
      :if={@kind == :money}
      field={@field}
      label={@label}
      type="text"
      inputmode="decimal"
      value={Delivest.Money.input(@field.value)}
    />
    <.input :if={@kind == :phone} field={@field} label={@label} type="tel" inputmode="tel" />
    <.input
      :if={@kind == :address}
      field={@field}
      label={@label}
      type="text"
      autocomplete="street-address"
    />
    """
  end

  @doc "Branch address adapter delegates to the existing location field group; caller owns map/suggestion events."
  attr :form, Phoenix.HTML.Form, required: true
  attr :map, :boolean, default: false
  attr :suggestions, :list, default: []
  attr :target, :any, default: nil

  def address_field(assigns) do
    ~H"""
    <DelivestWeb.Staff.BranchLive.LocationFields.location_fields
      form={@form}
      map={@map}
      suggestions={@suggestions}
      target={@target}
    />
    """
  end

  @doc "Schedule adapter delegates the established branch hours editor and its server validation."
  attr :id, :string, required: true
  attr :working_hours, :map, required: true

  def schedule_editor(assigns) do
    ~H"""
    <.live_component
      module={DelivestWeb.Staff.BranchLive.WorkingHoursComponent}
      id={@id}
      working_hours={@working_hours}
    />
    """
  end
end
