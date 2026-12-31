# Компоненты нового экрана настроек

Сначала используйте `Layouts.staff_app` и существующий `page_title`: шапка, возврат, локальная навигация и действия страницы принадлежат оболочке. Для полей и компактных настроек используйте `CoreComponents.input`, `Staff.FoundationComponents.form_section` и `setting_row`. Для действий используйте `CoreComponents.button` с `variant` и `Staff.FoundationComponents.editor_actions`; для списков — общие table, empty state и `PaginationPolicy` (20/50/100). Сверяйте нужные состояния в `/staff/foundation-gallery` и исходники соответствующего компонента.

Минимальная разметка внутри существующего staff LiveView:

```heex
<.form for={@form} id="example-settings" phx-change="validate" phx-submit="save">
  <.form_section id="example-section" title="Уведомления" layout="settings">
    <.setting_row id="example-name" label="Название" description="Видно сотрудникам" control_id="example-name-input">
      <:control :let={described_by}>
        <.input field={@form[:name]} id="example-name-input" type="text" aria-describedby={described_by} />
      </:control>
    </.setting_row>
  </.form_section>
  <.editor_actions id="example-actions" patch={@back_path} />
</.form>
```

Рабочий пример этой композиции уже рендерится в [foundation gallery](../../../lib/delivest_web/live/staff/foundation_gallery_live.ex) (`?view=settings`, `#gallery-baseline-compact-form`). В нём `form_section`, `setting_row`, `input` и общие действия формы; адресный LiveView test проверяет их DOM после компиляции. Разметка примера не содержит raw `<button`, а для него не добавлялись CSS или JS.

Проверяйте сигнатуры слотов в [foundation_components.ex](../../../lib/delivest_web/components/staff/foundation_components.ex) перед копированием примера: у конкретной формы могут быть дополнительные поля и права. Собственный CSS/JS и HTML-кнопка для обычного действия не нужны. Нативные `label` для upload, `summary` для раскрытия и предметные плитки POS/каталога сохраняют собственную семантику.

Адресная защита: `python3 scripts/admin_ui_guard.py --selftest` и `python3 scripts/admin_ui_guard.py` из `server`. Guard проверяет новый diff относительно неизменного baseline `4bad4fa8`, включая staff LiveView, staff components, staff layout и CSS. Для специализированного нового контроля рядом с ним нужен `admin-ui-guard: specialized <причина>`.

[Сопоставимый пересчёт](audit.json) воспроизводится `python3 scripts/admin_ui_audit.py --write`. Это текстовые regex по тому же scope, что в [исходном аудите](../../../../../tasks/admin-ui/audit.md), а не проверка отсутствия визуальных дублей.
