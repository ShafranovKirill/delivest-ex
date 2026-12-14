defmodule DelivestWeb.Staff.ProductLive.Operations do
  use DelivestWeb, :live_view
  alias Delivest.{Features, Identity, Net.ProductOperations}
  alias Delivest.Net.ProductWorkbook
  import DelivestWeb.Staff.FoundationComponents, only: [status_badge: 1]

  on_mount {DelivestWeb.Hooks.Permission, "products.read"}

  @impl true
  def mount(params, _session, socket) do
    selected_ids =
      case Map.get(params, "ids") do
        ids when is_list(ids) ->
          ids
          |> Enum.filter(&match?({:ok, _}, Ecto.UUID.cast(&1)))
          |> Enum.uniq()
          |> Enum.take(1000)

        _ ->
          []
      end

    targets =
      socket.assigns.current_staff
      |> Identity.list_branch_for_staff()
      |> Enum.reject(&(&1.id == socket.assigns.current_branch.id))

    {:ok,
     socket
     |> assign(
       page_title: "Товарные операции",
       targets: targets,
       selected_ids: selected_ids,
       return_params:
         Map.take(params, ~w(search page page_size order_by order_directions filters stopped)),
       preview: nil,
       operation: nil,
       error: nil,
       summary: nil,
       applying: false,
       copy_target_id: nil,
       import_enabled?: import_enabled?(socket),
       template_url: template_url()
     )
     |> allow_upload(:workbook,
       accept: ~w(.xlsx),
       max_entries: 1,
       max_file_size: ProductWorkbook.limits().compressed
     )}
  end

  @impl true
  def handle_event("validate_upload", _params, socket) do
    {:noreply, assign(maybe_clear_import_preview(socket), error: nil)}
  end

  def handle_event("cancel_workbook", %{"ref" => ref}, socket) do
    socket = cancel_upload(socket, :workbook, ref)
    {:noreply, assign(maybe_clear_import_preview(socket), error: nil)}
  end

  def handle_event("change_copy_target", %{"target_branch_id" => id}, socket) do
    socket =
      if id != socket.assigns.copy_target_id and socket.assigns.operation == :copy,
        do: assign(socket, preview: nil, operation: nil, error: nil),
        else: socket

    {:noreply, assign(socket, copy_target_id: id)}
  end

  def handle_event("discard_preview", _, socket),
    do: {:noreply, assign(socket, preview: nil, operation: nil, error: nil)}

  def handle_event("preview_import", _params, socket) do
    case uploaded_entries(socket, :workbook) do
      {[_entry], []} ->
        [file] =
          consume_uploaded_entries(socket, :workbook, fn %{path: path}, _entry ->
            {:ok, File.read(path)}
          end)

        result =
          with {:ok, binary} <- file do
            ProductOperations.import_preview(
              Identity.fresh_staff(socket.assigns.current_staff),
              socket.assigns.current_branch.id,
              binary
            )
          end

        set_preview(socket, result, :import)

      {[], []} ->
        {:noreply, assign(socket, error: "Выберите файл .xlsx размером до 5 МБ")}

      {_, [_entry | _rest]} ->
        {:noreply, assign(socket, error: "Дождитесь окончания загрузки файла")}
    end
  end

  def handle_event("preview_copy", %{"target_branch_id" => target_id}, socket) do
    set_preview(
      assign(socket, copy_target_id: target_id),
      ProductOperations.copy_preview(
        Identity.fresh_staff(socket.assigns.current_staff),
        if(socket.assigns.selected_ids == [], do: :all, else: socket.assigns.selected_ids),
        socket.assigns.current_branch.id,
        target_id
      ),
      :copy
    )
  end

  def handle_event("apply", _params, %{assigns: %{preview: nil}} = socket) do
    {:noreply,
     assign(socket, error: "Предпросмотр устарел. Подготовьте его заново.", applying: false)}
  end

  def handle_event("apply", params, socket) do
    socket = assign(socket, applying: true)

    choices =
      socket.assigns.preview.rows
      |> Enum.reduce(%{}, fn row, acc ->
        case get_in(params, ["choices", to_string(row.line)]) do
          choice when choice in ["skip", "update"] ->
            Map.put(acc, row.values["source_key"], choice)

          _ ->
            acc
        end
      end)

    case ProductOperations.apply_changes(
           Identity.fresh_staff(socket.assigns.current_staff),
           socket.assigns.preview,
           choices
         ) do
      {:ok, summary} ->
        {:noreply,
         socket
         |> assign(preview: nil, summary: summary, error: nil, applying: false)
         |> push_event("staff:form-saved", %{})}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           error: "Не удалось применить: #{human_error(reason)}. Обновите предпросмотр.",
           applying: false
         )}
    end
  end

  @impl true
  def handle_info(:features_changed, socket) do
    enabled? = import_enabled?(socket)

    socket =
      if enabled? do
        socket
      else
        socket
        |> cancel_workbook_uploads()
        |> maybe_clear_import_preview()
      end

    {:noreply, assign(socket, import_enabled?: enabled?)}
  end

  defp import_enabled?(socket),
    do: Features.enabled?("product_import", {:branch, socket.assigns.current_branch.id})

  defp template_url do
    example = %{
      "source_key" => "sample-sku",
      "name" => "Пример товара",
      "price_rub" => "250,00",
      "measure_unit" => "g",
      "is_active" => "false"
    }

    {:ok, workbook} = ProductWorkbook.encode([example])

    "data:application/vnd.openxmlformats-officedocument.spreadsheetml.sheet;base64," <>
      Base.encode64(workbook)
  end

  defp cancel_workbook_uploads(socket) do
    Enum.reduce(socket.assigns.uploads.workbook.entries, socket, fn entry, socket ->
      cancel_upload(socket, :workbook, entry.ref)
    end)
  end

  defp maybe_clear_import_preview(%{assigns: %{operation: :import}} = socket),
    do: assign(socket, preview: nil, operation: nil, applying: false)

  defp maybe_clear_import_preview(socket), do: socket

  defp set_preview(socket, {:ok, preview}, operation),
    do:
      {:noreply, assign(socket, preview: preview, operation: operation, error: nil, summary: nil)}

  defp set_preview(socket, {:error, reason}, _),
    do:
      {:noreply,
       assign(socket, error: "Ошибка предпросмотра: #{human_error(reason)}", preview: nil)}

  defp human_error({:row, line, reason}), do: "строка #{line}: #{human_error(reason)}"
  defp human_error([reason | _]), do: human_error(reason)
  defp human_error(:stale_preview), do: "данные изменились после предпросмотра"
  defp human_error(:stale_source), do: "исходный товар изменился"
  defp human_error(:forbidden), do: "недостаточно прав"
  defp human_error(:forbidden_category), do: "нет права создать категорию"
  defp human_error(:crm_owned_menu), do: "каталогом целевого филиала управляет CRM"
  defp human_error(:same_branch), do: "выберите другой филиал"
  defp human_error(:invalid_product_fields), do: "проверьте поля товара и цену"
  defp human_error(:missing_measure_unit), do: "укажите единицу измерения"
  defp human_error(:invalid_boolean), do: "логическое поле должно быть true или false"
  defp human_error(:invalid_integer), do: "ожидается целое число"
  defp human_error(:invalid_number), do: "ожидается число"
  defp human_error(:invalid_tags), do: "теги должны быть массивом JSON из строк"
  defp human_error(:invalid_category_reference), do: "категория недоступна"
  defp human_error(:invalid_modifier_reference), do: "группа модификаторов недоступна"

  defp human_error(:forbidden_modifier_reference),
    do: "нет права читать группы модификаторов целевого филиала"

  defp human_error(:invalid_media_reference), do: "фотография недоступна"
  defp human_error(:shared_or_forbidden_target), do: "общий товар нельзя обновить"
  defp human_error(:deleted_target), do: "товар с этим ключом удалён в целевом филиале"

  defp human_error(:invalid_source_keys),
    do: "ключи товаров пусты, повторяются или слишком длинные"

  defp human_error(:invalid_header), do: "заголовок не соответствует шаблону v1"
  defp human_error(:unsafe_xml), do: "файл содержит небезопасное содержимое"
  defp human_error(:invalid_archive_entries), do: "файл содержит недопустимые элементы"
  defp human_error(:workbook_too_large), do: "книга превышает допустимый размер"
  defp human_error(:file_too_large), do: "файл превышает 5 МБ"
  defp human_error(:too_many_rows), do: "в книге больше 1000 товаров"
  defp human_error(:invalid_relationships), do: "не найден лист Products или есть внешние связи"
  defp human_error(_), do: "проверьте файл и права доступа"

  defp row_status(:new), do: "новый"
  defp row_status(:match), do: "совпадение по ключу"
  defp row_status(:error), do: "ошибка"

  defp row_tone(:new), do: :success
  defp row_tone(:match), do: :info
  defp row_tone(:error), do: :error

  defp workbook_upload_error(:too_large), do: "Файл превышает 5 МБ."
  defp workbook_upload_error(:not_accepted), do: "Выберите файл .xlsx."
  defp workbook_upload_error(:too_many_files), do: "Выберите один файл."
  defp workbook_upload_error(_), do: "Не удалось загрузить файл."

  def staff_page_header(assigns) do
    ~H"""
    <.page_header
      title="Товарные операции"
      subtitle="Экспорт, импорт и копирование товаров филиала"
    >
      <:actions>
        <.link
          id="product-operations-back"
          navigate={~p"/staff/b/#{@current_branch}/products?#{@return_params}"}
          class="staff-button staff-button-ghost"
        >{gettext("Back to products")}</.link>
      </:actions>
    </.page_header>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="grid items-stretch gap-4 md:grid-cols-2 xl:grid-cols-3">
        <.card id="workbook-export" class="min-w-0 space-y-3 p-4">
          <h2 class="font-semibold">Экспорт Excel</h2>
          <p class="text-sm staff-muted">
            Товары филиала {@current_branch.name} в формате .xlsx. Цены указаны в рублях.
          </p>
          <div class="flex flex-wrap gap-2">
            <.link href={~p"/staff/b/#{@current_branch}/products/workbook"} class="staff-button">
              <.icon name="hero-arrow-down-tray" class="size-4" /> Скачать .xlsx
            </.link>
            <a
              id="workbook-template"
              href={@template_url}
              download="products-template-v1.xlsx"
              class="staff-button staff-button-ghost"
            >
              Скачать шаблон
            </a>
          </div>
        </.card>
        <.card
          :if={@import_enabled?}
          id="workbook-import"
          class="min-w-0 space-y-3 p-4"
        >
          <h2 class="font-semibold">Импорт Excel</h2>
          <p id="workbook-help" class="text-sm staff-muted">
            Назначение — {@current_branch.name}. До 5 МБ и 1000 строк. Укажите постоянный ключ в столбце source_key. Замените строку примера своими данными.
          </p>
          <.form
            for={nil}
            id="workbook-upload-form"
            phx-submit="preview_import"
            phx-change="validate_upload"
            class="space-y-3"
          >
            <div class="space-y-2" data-slot="field">
              <label for={@uploads.workbook.ref} class="block text-sm font-medium">Файл .xlsx</label>
              <.live_file_input
                upload={@uploads.workbook}
                class="staff-file-input w-full"
                aria-describedby="workbook-help"
              />
              <p
                :for={error <- upload_errors(@uploads.workbook)}
                role="alert"
                class="text-sm text-error"
              >
                {workbook_upload_error(error)}
              </p>
            </div>
            <div
              :for={entry <- @uploads.workbook.entries}
              id={"workbook-entry-#{entry.ref}"}
              class="space-y-2 rounded-md border border-base-300 p-2"
            >
              <div class="flex items-center justify-between gap-2">
                <p class="min-w-0 break-all text-sm">{entry.client_name} · {entry.progress}%</p>
                <button
                  type="button"
                  phx-click="cancel_workbook"
                  phx-value-ref={entry.ref}
                  class="staff-button staff-button-ghost staff-icon-button"
                  aria-label="Убрать файл"
                ><.icon name="hero-x-mark" class="size-4" /></button>
              </div>
              <progress
                :if={!entry.done?}
                class="block w-full accent-primary"
                max="100"
                value={entry.progress}
                aria-label={"Загрузка #{entry.client_name}"}
              />
              <p
                :for={error <- upload_errors(@uploads.workbook, entry)}
                role="alert"
                class="text-sm text-error"
              >
                {workbook_upload_error(error)}
              </p>
            </div>
            <button
              type="submit"
              class="staff-button staff-button-primary"
              disabled={@uploads.workbook.entries == []}
              phx-disable-with="Читаем файл…"
            >Предпросмотр</button>
          </.form>
        </.card>
        <.card id="product-copy" class="min-w-0 space-y-3 p-4">
          <h2 class="font-semibold">Копирование</h2>
          <p class="text-sm staff-muted">
            Источник — {@current_branch.name}. {if @selected_ids == [],
              do: "Все товары филиала.",
              else: "Выбрано товаров: #{length(@selected_ids)}."}
          </p>
          <.form
            for={nil}
            id="copy-preview-form"
            phx-change="change_copy_target"
            phx-submit="preview_copy"
            class="space-y-3"
          >
            <.input
              id="copy-target"
              type="select"
              name="target_branch_id"
              value={@copy_target_id}
              label="Целевой филиал"
              prompt="Выберите филиал"
              options={Enum.map(@targets, &{&1.name, &1.id})}
              required
              disabled={@targets == []}
            />
            <button
              type="submit"
              class="staff-button staff-button-primary"
              disabled={@targets == []}
              phx-disable-with="Готовим предпросмотр…"
            >Предпросмотр</button>
          </.form>
          <p :if={@targets == []} class="text-sm staff-muted">
            Нет доступных филиалов для копирования.
          </p>
        </.card>
      </div>
      <p :if={@error} id="operations-error" class="staff-alert" role="alert">
        <.icon name="hero-exclamation-circle" class="size-4 shrink-0" /> {@error}
      </p>
      <p :if={@summary} id="operations-result" class="staff-alert staff-alert-neutral" role="status">
        <.icon name="hero-check-circle" class="size-4 shrink-0" />
        Создано: {@summary.created}, обновлено: {@summary.updated}, пропущено: {@summary.skipped}
      </p>
      <.card
        :if={@preview}
        id="operations-preview"
        class="space-y-4 p-4"
      >
        <div class="space-y-2">
          <h2 class="font-semibold">
            {if @operation == :copy, do: "Предпросмотр копирования", else: "Предпросмотр импорта"}
          </h2>
          <p class="text-sm staff-muted">
            Назначение — {if @operation == :copy,
              do: target_name(@targets, @preview.branch_id),
              else: @current_branch.name}.
          </p>
          <div class="flex flex-wrap gap-2">
            <span class="staff-badge">Новых {Map.get(@preview.counts, :new, 0)}</span>
            <span class="staff-badge">Совпадений {Map.get(@preview.counts, :match, 0)}</span>
            <span class={["staff-badge", Map.has_key?(@preview.counts, :error) && "text-error"]}>Ошибок {Map.get(
              @preview.counts,
              :error,
              0
            )}</span>
          </div>
        </div>
        <.form
          for={nil}
          id="operations-apply-form"
          data-staff-dirty
          phx-submit="apply"
          class="space-y-4"
        >
          <.table
            id="operation-rows"
            rows={@preview.rows}
            row_id={fn row -> "operation-row-#{row.line}" end}
            empty_title="В источнике нет товаров для переноса."
          >
            <:col :let={row} label="Строка" numeric>{row.line}</:col>
            <:col :let={row} label="Товар">{row.values["name"]}</:col>
            <:col :let={row} label="Ключ">
              <span class="break-all font-mono text-xs">{row.values["source_key"]}</span>
            </:col>
            <:col :let={row} label="Состояние">
              <.status_badge
                id={"operation-status-#{row.line}"}
                label={row_status(row.status)}
                tone={row_tone(row.status)}
              />
              <p :if={row.errors != []} class="mt-1 text-xs text-error">{human_error(row.errors)}</p>
            </:col>
            <:col :let={row} label="Действие">
              <span :if={row.status == :new}>Создать</span>
              <span :if={row.status == :error}>—</span>
              <.select_control :if={row.status == :match} id={"operation-choice-#{row.line}"}>
                <select
                  id={"operation-choice-#{row.line}"}
                  name={"choices[#{row.line}]"}
                  class="staff-select staff-select-sm"
                  aria-label={"Действие для строки #{row.line}"}
                  aria-describedby={!row.update_allowed && "operation-choice-hint-#{row.line}"}
                >
                  <option value="skip">Пропустить</option>
                  <option value="update" disabled={!row.update_allowed}>Обновить</option>
                </select>
              </.select_control>
              <p
                :if={row.status == :match and not row.update_allowed}
                id={"operation-choice-hint-#{row.line}"}
                class="mt-1 text-xs staff-muted"
              >
                Обновление недоступно для общего товара или без права на изменение.
              </p>
            </:col>
          </.table>
          <p :if={Map.has_key?(@preview.counts, :error)} class="text-sm text-error">
            Исправьте ошибки в источнике и подготовьте новый предпросмотр.
          </p>
          <div class="flex flex-wrap justify-end gap-2 border-t border-base-300 pt-4">
            <button type="button" phx-click="discard_preview" class="staff-button staff-button-ghost">Отменить</button>
            <button
              type="submit"
              class="staff-button staff-button-primary"
              disabled={@preview.rows == [] or Map.has_key?(@preview.counts, :error) or @applying}
              phx-disable-with="Применяем…"
            >Применить</button>
          </div>
        </.form>
      </.card>
    </div>
    """
  end

  defp target_name(branches, id) do
    case Enum.find(branches, &(&1.id == id)) do
      nil -> "Целевой филиал"
      branch -> branch.name
    end
  end
end
