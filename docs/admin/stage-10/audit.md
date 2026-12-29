# Повторный аудит исходных текстовых совпадений

Срез 30.12.2026. Команда `python3 scripts/admin_ui_audit.py --write` пересчитывает точные восемь regex из `tasks/admin-ui/audit.md` по `.ex/.heex` в `live/staff`; `make admin-ui-check` проверяет актуальность JSON и guard. Scope расширился со 176 до 177 файлов. [Полный счёт по файлам и выражениям](audit.json).

| Категория | Исходно | Сейчас | Файлов сейчас |
| --- | ---: | ---: | ---: |
| `staff-button-(ghost/primary/outline/danger)` | 445 | 17 | 12 |
| `<.input` | 343 | 366 | 64 |
| `<.form_section` | 28 | 36 | 18 |
| `<.editor_actions` / `<.form_actions` | 3 | 5 | 4 |
| `<.data_table` / `<.table` | 81 | 88 | 60 |
| `<button` | 369 | 20 | 16 |
| `<.form` | 79 | 82 | 60 |
| `<.error_summary` | 14 | 14 | 14 |

Эти числа являются текстовыми совпадениями, включая объявления/разметку галереи и внутреннюю структуру. Рост вызовов общего API отражает миграцию и новые страницы. Он не означает рост дублей.

## Разбор остатков

- 17 вхождений класса разобраны построчно ниже. `Core.button` принимает `class`, распознаёт legacy variant tokens и при явном `variant` удаляет конфликтующие токены (см. `core_components.ex:104–154`). Семантика `label`/`summary` и состояние `has-checked:` отличаются от обычного действия.
- 20 raw `<button` разобраны построчно ниже. Они сохраняют предметные selector/disclosure/drag/switch/overlay semantics. Обычные delete/remove/add/detail действия из прошлого пересчёта переведены на `Core.button`; новый стандартный action должен использовать тот же API.
- Цветовые литералы в `staff*.css`: 67 совпадений. 50 находятся в `staff_theme.css` — определения светлой/тёмной палитры и opacity/shadow; остальные 17 — тени/overlay в 6 файлах компонентов, формы, операций, календаря и sidebar. Литералов локальных foreground/background/border цветов вне палитры не выявлено. Guard запрещает новые локальные литералы в staff CSS/коде, включая staff layout, без объяснённого специализированного случая.

Guard — diff gate относительно неизменного `docs/admin/ui-legacy-baseline.json` (`4bad4fa8`), а не проверка всего старого файла на ноль совпадений. В scope теперь входят `layouts.ex` и `layouts/staff_app.html.heex`; публичный layout остаётся вне staff gate. [Правило выбора и минимальный экран](component-guide.md).

### Все 17 class matches

| Файл и строка | Совпадений | Причина |
| --- | ---: | --- |
| `pos_live/index.ex:478` | 1 | selected product tile `label`, `has-checked:` |
| `franchise_live/image_uploads.ex:74` | 1 | upload `label` |
| `promotion_live/promotion_form_component.ex:1033,1238,1473,1474` | 4 | native `summary`, затем radio/checkbox `label` состояния |
| `promotion_live/product_sale_form_component.ex:216` | 1 | mode radio `label` |
| `order_live/components/order_card_component.ex:154,1017` | 2 | `Core.button` icon compatibility, native `summary` |
| `product_live/products.ex:767` | 1 | native `summary` |
| `branch_live/intake_controls.ex:28` | 1 | `Core.button` class compatibility |
| `product_live/tags.ex:270` | 1 | upload `label` |
| `product_live/bulk.ex:483` | 1 | `Core.button` icon compatibility |
| `order_live/components/orders_toolbar.ex:55,97` | 2 | date popover `Core.button` class compatibility |
| `client_live/show.ex:458` | 1 | raw disclosure с `aria-expanded`/`aria-controls` |
| `order_live/components/status_tabs.ex:35` | 1 | tab `Core.button` class compatibility |

### Все 20 raw button tags

| Файл и строка | Причина / оставшаяся работа |
| --- | --- |
| `branch_live/edit.ex:726` | disclosure удаления с `aria-expanded`/`aria-controls` |
| `branch_live/intake_controls.ex:228` | dialog overlay close |
| `branch_live/location_fields.ex:30` | selectable location row |
| `client_live/show.ex:452` | disclosure истории заказа |
| `delivery_live/zone_panel.ex:97` | zone selector с `aria-pressed` |
| `integration_live/routes.ex:134` | native switch с `aria-checked` |
| `marketing_live/policy_editor.ex:126,226` | policy branch/channel selectable chips |
| `marketing_live/policy_report.ex:205` | comparison policy chip |
| `order_live/components/cart_component.ex:67` | cart out-of-stock item control |
| `order_live/components/catalog_component.ex:116,156` | catalog product tile, mobile cart disclosure |
| `order_live/components/order_card_component.ex:772` | customer disclosure/focus target |
| `order_live/components/tabs_component.ex:13,32` | compact cart/details tabs |
| `pos_live/index.ex:439` | POS product tile |
| `product_live/product_picker.ex:211` | category disclosure |
| `receipt_live/printing.ex:474,490` | receipt layout editor drag handle/select tile; `SortablePrintLayout` опирается на `.row-handle`, `.print-block`, `data-id` |
| `settings_live/index.ex:459` | native feature switch с `aria-checked` |

Вне `staff_theme.css` 17 CSS literal matches: `staff_components.css:144,147,212,282,295,307,381`; `staff_form_controls.css:84`; `staff_operations.css:160,188,430`; `staff_shadcn.css:55,57,121`; `staff_sidebar.css:232`; `staff_sidebar_menus.css:47` (два `rgb`). По исходным декларациям это 12 `box-shadow` и 5 backdrop/overlay backgrounds. Selector `#orders-filters` в строке 430 не является цветовым литералом.

Превью чека специально сохраняет белую бумагу и чёрную печать независимо от темы. Управляющие элементы поверх бумаги (`row-handle`, подпись блока, пустая dropzone, выделение блока) используют теперь чёрный с 75% opacity на белом; исходные `text-gray-400` на белом не обеспечивали достаточный контраст. Само содержимое печатного документа и PDF не менялось.
