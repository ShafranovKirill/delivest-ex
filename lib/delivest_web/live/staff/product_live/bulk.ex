defmodule DelivestWeb.Staff.ProductLive.Bulk do
  use DelivestWeb, :live_view

  alias Delivest.{Identity, Media, Net}
  alias Delivest.Integrations.Crm
  alias DelivestWeb.Staff.ProductLive.BulkRows

  on_mount {DelivestWeb.Hooks.Permission, "products.create"}

  @initial_rows 5

  @impl true
  def mount(_params, _session, socket) do
    if Delivest.Gateway.crm?(socket.assigns.current_branch, :menu) do
      {:ok, push_navigate(socket, to: ~p"/staff/b/#{socket.assigns.current_branch}/products")}
    else
      {:ok, init(socket)}
    end
  end

  defp init(socket) do
    socket =
      socket
      |> assign(
        page_title: gettext("Bulk add products"),
        branch_id: socket.assigns.current_branch.id,
        rows: [],
        errors: %{},
        show_errors: false
      )
      |> add_rows(@initial_rows)

    socket
  end

  @impl true
  def handle_event("change", params, socket),
    do: {:noreply, socket |> apply_changes(params) |> validate()}

  def handle_event("paste", %{"row" => row_id, "column" => column, "text" => text}, socket) do
    with %{id: id} <- find_row(socket, row_id), true <- column in BulkRows.columns() do
      {:noreply, socket |> fill_rows(id, BulkRows.paste(text, column)) |> validate()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_rows", %{"count" => count}, socket) when count in ["1", "10"] do
    {:noreply, add_rows(socket, String.to_integer(count))}
  end

  def handle_event("add_rows", _, socket), do: {:noreply, socket}

  def handle_event("remove_row", %{"id" => id}, socket) do
    case find_row(socket, id) do
      %{id: row_id} = row ->
        {:noreply,
         socket
         |> cancel_photos(row)
         |> disallow_upload(upload_name(row_id))
         |> assign(rows: Enum.reject(socket.assigns.rows, &(&1.id == row_id)))
         |> validate()}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel_photo", %{"id" => id, "ref" => ref}, socket) do
    case find_row(socket, id) do
      %{id: row_id} ->
        {:noreply, socket |> cancel_upload(upload_name(row_id), ref) |> validate()}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("save", params, socket),
    do: {:noreply, socket |> apply_changes(params) |> validate() |> save()}

  defp find_row(socket, id), do: Enum.find(socket.assigns.rows, &(to_string(&1.id) == id))

  defp apply_changes(socket, params) do
    rows =
      Enum.map(socket.assigns.rows, fn row ->
        case get_in(params, ["rows", to_string(row.id)]) do
          nil -> row
          values -> %{row | values: Map.merge(row.values, Map.take(values, BulkRows.columns()))}
        end
      end)

    assign(socket, rows: rows)
  end

  defp save(socket) do
    filled = filled_rows(socket.assigns)
    socket = assign(socket, show_errors: true)

    cond do
      filled == [] ->
        put_flash(socket, :error, gettext("Fill in at least one product"))

      Enum.any?(filled, &Map.has_key?(socket.assigns.errors, &1.id)) ->
        put_flash(socket, :error, gettext("Fix the highlighted cells"))

      Enum.any?(filled, &uploading?(socket, &1)) ->
        put_flash(socket, :error, gettext("Wait until the photos finish uploading"))

      true ->
        create(socket, filled)
    end
  end

  defp with_crm_id(attrs, provider) do
    case Map.pop(attrs, "external_id") do
      {nil, attrs} -> attrs
      {crm_id, attrs} -> Map.put(attrs, "crm_ids", %{to_string(provider) => crm_id})
    end
  end

  defp create(socket, rows) do
    staff = Identity.fresh_staff(socket.assigns.current_staff)

    if Identity.authorize(staff, "products.create", socket.assigns.branch_id) != :ok do
      put_flash(socket, :error, gettext("Permission denied"))
    else
      create_authorized(socket, rows, staff)
    end
  end

  defp create_authorized(socket, rows, staff) do
    provider = Crm.default_provider(socket.assigns.branch_id)

    products =
      Enum.map(rows, fn row ->
        {attrs, _errors} = BulkRows.validate(row.values)

        attrs
        |> with_crm_id(provider)
        |> Map.put("media_id", consume_photo(socket, row, staff))
      end)

    case Net.import_products(staff, socket.assigns.branch_id, products) do
      {:ok, created} ->
        socket
        |> put_flash(:info, gettext("Products added: %{count}", count: length(created)))
        |> push_navigate(to: ~p"/staff/b/#{socket.assigns.current_branch}/products")

      {:error, :forbidden} ->
        put_flash(socket, :error, gettext("Permission denied"))

      {:error, _reason} ->
        put_flash(socket, :error, gettext("Failed to add products"))
    end
  end

  defp consume_photo(socket, row, staff) do
    socket
    |> consume_uploaded_entries(upload_name(row.id), fn meta, entry ->
      Media.create_file(%{
        "bucket" => meta.bucket,
        "key" => meta.key,
        "original_name" => entry.client_name,
        "mime_type" => entry.client_type,
        "size" => entry.client_size,
        "context" => "product",
        "is_private" => false,
        "owner_id" => staff.id
      })
      |> then(&{:ok, &1})
    end)
    |> Enum.find_value(fn
      {:ok, file} -> file.id
      _error -> nil
    end)
  end

  defp filled_rows(assigns),
    do: Enum.reject(assigns.rows, &(BulkRows.blank?(&1.values) and photo(assigns, &1) == nil))

  defp validate(socket) do
    errors =
      socket.assigns
      |> filled_rows()
      |> Enum.flat_map(fn row ->
        case BulkRows.validate(row.values) do
          {_attrs, errors} when errors == %{} -> []
          {_attrs, errors} -> [{row.id, errors}]
        end
      end)
      |> Map.new()

    assign(socket, errors: errors)
  end

  defp fill_rows(socket, start_id, pasted) do
    rows = socket.assigns.rows
    start = Enum.find_index(rows, &(&1.id == start_id)) || length(rows)
    missing = start + length(pasted) - length(rows)
    socket = if missing > 0, do: add_rows(socket, missing), else: socket

    rows =
      socket.assigns.rows
      |> Enum.with_index()
      |> Enum.map(fn {row, index} ->
        case Enum.at(pasted, index - start) do
          values when index >= start and is_map(values) ->
            %{row | values: Map.merge(row.values, values)}

          _ ->
            row
        end
      end)

    assign(socket, rows: rows)
  end

  defp add_rows(socket, count) do
    taken = MapSet.new(socket.assigns.rows, & &1.id)
    room = BulkRows.max_rows() - length(socket.assigns.rows)

    ids =
      Stream.iterate(1, &(&1 + 1))
      |> Stream.reject(&MapSet.member?(taken, &1))
      |> Enum.take(max(0, min(count, room)))

    Enum.reduce(ids, socket, fn id, acc ->
      settings = Media.Config.upload_settings("image")

      acc
      |> allow_upload(upload_name(id),
        accept: settings.accept,
        max_entries: 1,
        max_file_size: settings.max_size,
        auto_upload: true,
        external: &presign/2
      )
      |> update(:rows, &(&1 ++ [%{id: id, values: BulkRows.blank_values()}]))
    end)
  end

  defp presign(entry, socket) do
    case Media.prepare_upload(socket.assigns.branch_id, "product", entry.client_name,
           public: true
         ) do
      {:ok, meta} -> {:ok, Map.put(meta, :uploader, "S3"), socket}
      {:error, _reason} -> {:error, %{reason: gettext("Could not generate upload URL")}, socket}
    end
  end

  defp cancel_photos(socket, row) do
    name = upload_name(row.id)

    Enum.reduce(socket.assigns.uploads[name].entries, socket, fn entry, acc ->
      cancel_upload(acc, name, entry.ref)
    end)
  end

  defp upload_name(id), do: String.to_atom("bulk_photo_#{id}")

  defp photo(assigns, row), do: List.first(assigns.uploads[upload_name(row.id)].entries)

  defp uploading?(socket, row) do
    case photo(socket.assigns, row) do
      nil -> false
      entry -> not entry.done?
    end
  end

  defp cell_error(assigns, row, column) do
    if assigns.show_errors or not BulkRows.blank?(row.values),
      do: get_in(assigns.errors, [row.id, column])
  end

  defp error_lines(rows, errors) do
    for {row, index} <- Enum.with_index(rows, 1), Map.has_key?(errors, row.id) do
      details =
        Enum.map_join(errors[row.id], "; ", fn {column, message} ->
          "#{BulkRows.label(column)} — #{message}"
        end)

      gettext("Row %{index}", index: index) <> ": " <> details
    end
  end

  defp column_class("name"), do: "min-w-48"
  defp column_class("description"), do: "min-w-64"
  defp column_class("category"), do: "min-w-36"
  defp column_class("external_id"), do: "min-w-28"
  defp column_class(_column), do: "min-w-24"

  def staff_page_header(assigns) do
    ~H"""
    <.page_header title={gettext("Bulk add products")}>
      <:actions>
        <.link
          navigate={~p"/staff/b/#{@current_branch}/products"}
          class="staff-button staff-button-ghost"
        >
          <.icon name="hero-arrow-left" class="size-4" /> {gettext("Back to products")}
        </.link>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <p id="bulk-products-help" class="text-sm staff-muted">
        {gettext("New products are unpublished. You can publish them after reviewing their cards.")}
      </p>
      <p id="bulk-paste-help" class="text-sm staff-muted">
        {gettext("Paste a range from a spreadsheet into the first cell of the destination range.")}
      </p>
      <.form
        for={%{}}
        id="bulk-products"
        phx-change="change"
        data-staff-dirty
        phx-submit="save"
        class="space-y-4"
      >
        <div
          id="bulk-table"
          phx-hook="BulkPaste"
          class="staff-card staff-table-scroll relative"
          tabindex="0"
          role="region"
          aria-label={gettext("Bulk add products")}
          aria-describedby="bulk-paste-help"
        >
          <table class="staff-table">
            <thead>
              <tr>
                <th scope="col" class="w-10">
                  <span aria-hidden="true">#</span><span class="sr-only">{gettext("Row")}</span>
                </th>
                <th :for={column <- BulkRows.columns()} scope="col" class={column_class(column)}>
                  {BulkRows.label(column)}<span :if={BulkRows.required?(column)} class="text-error">*</span>
                </th>
                <th scope="col" class="w-20 text-center">{gettext("Photo")}</th>
                <th scope="col" class="w-10"><span class="sr-only">{gettext("Actions")}</span></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={{row, index} <- Enum.with_index(@rows, 1)} id={"bulk-row-#{row.id}"}>
                <th scope="row" class="staff-muted tabular-nums">{index}</th>
                <td :for={column <- BulkRows.columns()} class="align-top">
                  <% error = cell_error(assigns, row, column) %>
                  <% id = "bulk-#{row.id}-#{column}" %>
                  <input
                    type="text"
                    id={id}
                    name={"rows[#{row.id}][#{column}]"}
                    value={row.values[column]}
                    data-row={row.id}
                    data-column={column}
                    phx-debounce="300"
                    aria-label={"#{gettext("Row %{index}", index: index)} · #{BulkRows.label(column)}"}
                    aria-invalid={error && "true"}
                    aria-describedby={error && "#{id}-error"}
                    class={[
                      "staff-input",
                      error && "staff-input-error staff-input-error"
                    ]}
                  />
                  <p :if={error} id={"#{id}-error"} class="mt-1 text-xs text-error">{error}</p>
                </td>
                <td class="p-1">
                  <.photo_cell
                    upload={@uploads[upload_name(row.id)]}
                    row_id={row.id}
                    index={index}
                  />
                </td>
                <td class="p-1">
                  <button
                    type="button"
                    class="staff-button staff-button-ghost staff-icon-button"
                    phx-click="remove_row"
                    phx-value-id={row.id}
                    title={gettext("Remove row")}
                    aria-label={"#{gettext("Remove row")} #{index}"}
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </td>
              </tr>
              <tr :if={@rows == []}>
                <td colspan={length(BulkRows.columns()) + 3} class="staff-muted">
                  {gettext("Add a row to enter a product.")}
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <button
            type="button"
            class="staff-button"
            phx-click="add_rows"
            phx-value-count="1"
            disabled={length(@rows) >= BulkRows.max_rows()}
          >
            <.icon name="hero-plus" class="size-4" /> {gettext("Add row")}
          </button>
          <button
            type="button"
            class="staff-button staff-button-ghost"
            phx-click="add_rows"
            phx-value-count="10"
            disabled={length(@rows) >= BulkRows.max_rows()}
          >
            {gettext("+10 rows")}
          </button>
        </div>

        <div
          :if={@show_errors and @errors != %{}}
          id="bulk-errors"
          class="staff-alert block space-y-1"
          role="alert"
        >
          <p :for={line <- error_lines(@rows, @errors)}>{line}</p>
        </div>

        <div class="staff-card sticky bottom-0 z-10 flex flex-wrap items-center justify-between gap-3 px-4 py-3">
          <span id="bulk-products-count" class="text-sm staff-muted" role="status">
            {gettext("Products to add: %{count}", count: length(filled_rows(assigns)))}
          </span>
          <button
            type="submit"
            class="staff-button staff-button-primary"
            phx-disable-with={gettext("Saving...")}
          >
            <.icon name="hero-check" class="size-4" /> {gettext("Save all")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr :upload, :any, required: true
  attr :row_id, :integer, required: true
  attr :index, :integer, required: true

  defp photo_cell(assigns) do
    assigns = assign(assigns, entry: List.first(assigns.upload.entries))

    ~H"""
    <div class="min-w-20 space-y-1">
      <div class="flex justify-center rounded-md focus-within:outline-2 focus-within:outline-offset-2 focus-within:outline-[var(--staff-ring)]">
        <.live_file_input
          upload={@upload}
          class={if(@entry, do: "hidden", else: "sr-only")}
          aria-label={"#{gettext("Upload photo")} · #{gettext("Row %{index}", index: @index)}"}
        />
        <div :if={@entry} class="flex items-start gap-1">
          <.live_img_preview
            entry={@entry}
            class="size-10 rounded-md border border-base-300 object-cover"
          />
          <button
            type="button"
            class="staff-button staff-button-ghost staff-icon-button"
            phx-click="cancel_photo"
            phx-value-id={@row_id}
            phx-value-ref={@entry.ref}
            title={gettext("Remove photo")}
            aria-label={"#{gettext("Remove photo")} · #{gettext("Row %{index}", index: @index)}"}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <label
          :if={!@entry}
          for={@upload.ref}
          class="staff-button staff-button-ghost staff-icon-button cursor-pointer"
          title={gettext("Upload photo")}
        >
          <.icon name="hero-camera" class="size-4" />
        </label>
      </div>
      <progress
        :if={@entry && !@entry.done?}
        class="block h-2 w-full accent-primary"
        max="100"
        value={@entry.progress}
        aria-label={"#{gettext("Photo")} · #{gettext("Row %{index}", index: @index)}"}
      />
      <p :for={error <- upload_errors(@upload)} role="alert" class="text-xs text-error">
        {upload_error_text(error)}
      </p>
      <p
        :for={error <- if(@entry, do: upload_errors(@upload, @entry), else: [])}
        role="alert"
        class="text-xs text-error"
      >
        {upload_error_text(error)}
      </p>
    </div>
    """
  end

  defp upload_error_text(:too_large), do: gettext("File is too large")
  defp upload_error_text(:not_accepted), do: gettext("Unsupported file type")
  defp upload_error_text(_error), do: gettext("Upload failed")
end
