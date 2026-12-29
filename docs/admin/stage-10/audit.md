# Повторный аудит исходных текстовых совпадений

Срез 30.12.2026. Команда `python3 scripts/admin_ui_audit.py --write` пересчитывает точные восемь regex из `tasks/admin-ui/audit.md` по `.ex/.heex` в `live/staff`; `make admin-ui-check` проверяет актуальность JSON и guard. Scope расширился со 176 до 177 файлов. [Полный счёт по файлам и выражениям](audit.json).

| Категория | Исходно | Сейчас | Файлов сейчас |
| --- | ---: | ---: | ---: |
| `staff-button-(ghost/primary/outline/danger)` | 445 | 19 | 13 |
| `<.input` | 343 | 366 | 64 |
| `<.form_section` | 28 | 36 | 18 |
| `<.editor_actions` / `<.form_actions` | 3 | 5 | 4 |
| `<.data_table` / `<.table` | 81 | 88 | 60 |
| `<button` | 369 | 30 | 20 |
| `<.form` | 79 | 82 | 60 |
| `<.error_summary` | 14 | 14 | 14 |

Эти числа являются текстовыми совпадениями, включая объявления/разметку галереи и внутреннюю структуру. Рост вызовов общего API отражает миграцию и новые страницы. Он не означает рост дублей.

## Разбор остатков

- 19 вхождений класса разобраны построчно ниже. `Core.button` принимает `class`, распознаёт legacy variant tokens и при явном `variant` удаляет конфликтующие токены (см. `core_components.ex:104–154`). Семантика `label`/`summary` и состояние `has-checked:`/`data-[state=on]:` отличаются от обычного действия.
- 30 raw `<button` разобраны построчно ниже. Часть — предметные интерактивные поверхности, но несколько мелких действий ещё используют локальные классы. Их нельзя объявлять устранёнными дублями; это явный остаток для последующей миграции. Новое стандартное действие должно использовать `Core.button`.
- Цветовые литералы в `staff*.css`: 67 совпадений. 50 находятся в `staff_theme.css` — определения светлой/тёмной палитры и opacity/shadow; остальные 17 — тени/overlay в 6 файлах компонентов, формы, операций, календаря и sidebar. Литералов локальных foreground/background/border цветов вне палитры не выявлено. Guard запрещает новые локальные литералы в staff CSS/коде, включая staff layout, без объяснённого специализированного случая.

Guard — diff gate относительно неизменного `docs/admin/ui-legacy-baseline.json` (`4bad4fa8`), а не проверка всего старого файла на ноль совпадений. В scope теперь входят `layouts.ex` и `layouts/staff_app.html.heex`; публичный layout остаётся вне staff gate. [Правило выбора и минимальный экран](component-guide.md).

### Все 19 class matches

| Файл и строка | Совпадений | Причина |
| --- | ---: | --- |
| `courier_live/index.ex:160` | 2 | `Core.button` с outline и ghost при selected state; compatibility parser |
| `pos_live/index.ex:478` | 1 | selected product tile `label`, `has-checked:` |
| `franchise_live/image_uploads.ex:74` | 1 | upload `label` |
| `promotion_live/promotion_form_component.ex:1033,1238,1468,1469` | 4 | native `summary`, затем radio/checkbox `label` состояния |
| `promotion_live/product_sale_form_component.ex:214` | 1 | mode radio `label` |
| `order_live/components/order_card_component.ex:154,1017` | 2 | `Core.button` icon compatibility, native `summary` |
| `product_live/products.ex:767` | 1 | native `summary` |
| `branch_live/intake_controls.ex:28` | 1 | `Core.button` class compatibility |
| `product_live/tags.ex:270` | 1 | upload `label` |
| `product_live/bulk.ex:483` | 1 | `Core.button` icon compatibility |
| `order_live/components/orders_toolbar.ex:55,97` | 2 | date popover `Core.button` class compatibility |
| `client_live/show.ex:458` | 1 | raw disclosure с `aria-expanded`/`aria-controls` |
| `order_live/components/status_tabs.ex:35` | 1 | tab `Core.button` class compatibility |

### Все 30 raw button tags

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
| `product_live/products.ex:948` | destructive dropdown item; локальный стиль остаётся |
| `promotion_live/product_sale_form_component.ex:184` | removal icon; локальный стиль остаётся |
| `promotion_live/promotion_form_component.ex:1286,1381` | removal icons; локальный стиль остаётся |
| `receipt_live/printing.ex:474,490,521,532,542,567` | receipt layout editor drag/select/add/remove; локальные цвета и действия остаются |
| `settings_live/index.ex:459` | native feature switch с `aria-checked` |
| `statistics_live/report_components.ex:119,331` | heatmap/day detail links; локальный стиль остаётся |

Вне `staff_theme.css` 17 CSS literal matches: `staff_components.css:144,147,212,282,295,307,381`; `staff_form_controls.css:84`; `staff_operations.css:160,188,430`; `staff_shadcn.css:55,57,121`; `staff_sidebar.css:232`; `staff_sidebar_menus.css:47` (два `rgb`). По исходным декларациям это 12 `box-shadow` и 5 backdrop/overlay backgrounds. Selector `#orders-filters` в строке 430 не является цветовым литералом.
