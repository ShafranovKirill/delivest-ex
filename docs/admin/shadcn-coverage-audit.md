# Аудит компонентов админки, 3 декабря 2026 года

В локальном демостенде Delivest под одной учётной записью Chromium открыл по прямому адресу 108 из 110 маршрутов инвентаря. Два маршрута перенаправили на другую страницу. Проверялось подключение LiveView и совпадение конечного пути. Для маршрутов с параметрами использован один пример. Другие роли, состояния данных, варианты параметров и 21 служебный маршрут требуют отдельной проверки.

## Изменения после аудита

- В истории клиента доступны старые заказы с постраничной выборкой в пределах разрешённых филиалов. История клиента и два отчётных списка используют общую пагинацию.
- В конструкторе акций общие поля используются для сертификата, условий и наград. Имена полей, единицы измерения и недоступные варианты сохранены.
- Из детализации тепловой карты можно открыть заказы выбранного филиала за дату и местный час с текущим способом получения. Ссылка учитывает право чтения заказов. Приём основан на переходе от даты к журналу в сохранённых материалах YCLIENTS проекта Ritmica.
- Два входных JS-модуля виджетов собираются вместе и переиспользуют React. Сумма размеров всех минифицированных файлов этих виджетов после пофайлового gzip уменьшилась с 274 898 до 176 151 байта. Это измерение сборки. Объём загрузки отдельного экрана зависит от открытых виджетов и кеша.

Целевой precommit охватил 82 теста, проверку инвентаря и строгий Credo. Сборка assets прошла. В Chromium проверены выбор в Combobox, открытие Calendar и переход из тепловой карты к отфильтрованным заказам.

## Замены после повторной сверки

| Поверхность | Реализация и граница |
| --- | --- |
| Командный поиск | [Command](../../assets/js/staff_command.jsx) получает доступные результаты поиска и ссылки от LiveView. Серверный поиск работает и при недоступном модуле. |
| Меню действий | [DropdownMenu](../../assets/js/staff_menus.jsx) используется для действий со строками, статусов заказов, печати и панелей разделов. Меню с вложенными полями сохраняют настоящие элементы формы. |
| Выбор и формы | [Select](../../assets/js/staff_select.jsx) отображает варианты одиночного выбора. Значения, блокировки и ошибки поступают из формы LiveView. Изменены фильтры, печать, график филиала, права и связанные настройки. |
| Диалоги | [AlertDialog](../../assets/js/staff_panels.jsx) отображает подтверждения. Подтверждённое действие получает исходный серверный обработчик. Панели с LiveComponent, загрузками и несохранённым вводом сохраняют нативный диалог. |
| Списки и отчёты | Общие Empty и Table заменили локальную разметку в маркетинговых отчётах, очередях, настройках и каталоге. Числовые столбцы и заголовки таблиц адаптируются к ширине экрана. |

Карты, графики, печатный макет и рабочие таймеры сохраняют свои предметные обработчики. Серверная разметка также нужна для LiveView-патчей, форм, ссылок, начального HTML и резервного управления. Происхождение компонентов и локальные адаптации перечислены в [описании registry](../../assets/js/shadcn/README.md).

После миграции прошли 695 серверных тестов, 26 тестов JS-хуков и 34 браузерных сценария в Chromium. Браузерные проверки выполнены на отдельном локальном сервере без автоматического обновления страницы. Проверка инвентаря, строгий Credo, сборка assets и проверка типов E2E прошли. При настройке бонусов общий диалог учитывает и правки в отдельных строках, и исключение товаров из программы до сохранения. В Chromium проверен возврат к форме с введённым значением после выбора «Остаться».

При повторной проверке настроек бонусов исправлены три сценария. Возврат цены и награды товара к сохранённым значениям снимает предупреждение об уходе. При ошибке лимита списания форма сохраняет ввод и связывает сообщение с полем. Ответы на сохранение правил филиала и общих правил относятся к конкретной форме. Прошли 18 адресных серверных тестов и 27 тестов JS-хуков. В Chromium проверена отмена правки бонуса с последующим уходом со страницы.

## Работа оператора и кухни

В Chromium оператор и кухня нашли заказ самовывоза по номеру, открыли карточку с экрана шириной 390 px и вернулись к тем же фильтрам с фокусом на заказе. При открытии единственного найденного заказа убрано ложное сообщение о пустой выдаче. Редактирование оплаты учитывает права сотрудника и блокировки заказа. Проверены выдача самовывоза, восстановление соединения и повторная отправка оформления после потери ответа.

На экранах 320 и 390 px проверены мобильная корзина оператора, готовность и отмена готовности заказа на кухне, выход из полноэкранного режима и раскрытие предстоящих заказов после изменения ширины. Кухонный экран освобождает блокировку сна при выходе. Подтверждение действий сохраняет текущую кнопку и фокус при медленной загрузке JS. [Сценарии оператора и кухни](../../../e2e/tests/staff-created-order.spec.ts) · [Мобильные проверки](../../../e2e/tests/staff-stage-five.spec.ts).

При медленной смене способа получения витрина могла отправить заказ с предыдущей версией корзины. Оформление теперь ждёт ответ, а при ошибке предлагает повторить обновление в той же форме. Для доставки в Chromium воспроизведены отказ и задержка обновления, затем оператор подтвердил заказ, кухня отметила готовность, а курьер отменил и повторил подтверждение передачи. [Сквозной сценарий доставки](../../../e2e/tests/delivery.spec.ts).

Финальный прогон 8 браузерных сценариев прошёл в Chromium. Также прошли 106 серверных тестов заказов, кухни, курьера, блокировок и инвентаря, 5 тестов опроса касс, 36 тестов JS-хуков и 31 тест корзины и заказа.

## Проверка маршрутов в Chromium

| Маршрут из инвентаря | Результат |
| --- | --- |
| `/staff/analytics/:section` | Открылся |
| `/staff/analytics/advertising` | Открылся |
| `/staff/b/:branch_slug/advertising-links` | Открылся |
| `/staff/b/:branch_slug/analytics/:section` | Открылся |
| `/staff/b/:branch_slug/categories/:id/edit` | Открылся |
| `/staff/b/:branch_slug/categories/:id/products` | Открылся |
| `/staff/b/:branch_slug/categories/new` | Открылся |
| `/staff/b/:branch_slug/categories` | Открылся |
| `/staff/b/:branch_slug/couriers` | Открылся |
| `/staff/b/:branch_slug/dashboard` | Открылся |
| `/staff/b/:branch_slug/deliveries` | Открылся |
| `/staff/b/:branch_slug/delivery/address` | Открылся |
| `/staff/b/:branch_slug/delivery/couriers` | Открылся |
| `/staff/b/:branch_slug/delivery/zones` | Открылся |
| `/staff/b/:branch_slug/delivery` | Открылся |
| `/staff/b/:branch_slug/finance/payments` | Открылся |
| `/staff/b/:branch_slug/finance/receipts` | Открылся |
| `/staff/b/:branch_slug/finance/transactions` | Открылся |
| `/staff/b/:branch_slug/integrations/dadata` | Открылся |
| `/staff/b/:branch_slug/integrations/fiscal` | Открылся |
| `/staff/b/:branch_slug/integrations/frontpad` | Открылся |
| `/staff/b/:branch_slug/integrations/iiko` | Открылся |
| `/staff/b/:branch_slug/integrations/recovery` | Открылся |
| `/staff/b/:branch_slug/integrations/rkeeper` | Открылся |
| `/staff/b/:branch_slug/integrations/routes` | Открылся |
| `/staff/b/:branch_slug/integrations/vk-ads` | Открылся |
| `/staff/b/:branch_slug/integrations/yandex-delivery` | Открылся |
| `/staff/b/:branch_slug/integrations/yandex-eda` | Открылся |
| `/staff/b/:branch_slug/integrations/ycart` | Открылся |
| `/staff/b/:branch_slug/integrations/yookassa` | Открылся |
| `/staff/b/:branch_slug/integrations/zvonok` | Открылся |
| `/staff/b/:branch_slug/integrations` | Открылся |
| `/staff/b/:branch_slug/kitchen` | Открылся |
| `/staff/b/:branch_slug/loyalty` | Открылся |
| `/staff/b/:branch_slug/menu/popular` | Открылся |
| `/staff/b/:branch_slug/orders/:id/edit` | Перенаправление |
| `/staff/b/:branch_slug/orders/:id` | Открылся |
| `/staff/b/:branch_slug/orders/new` | Открылся |
| `/staff/b/:branch_slug/orders` | Открылся |
| `/staff/b/:branch_slug/pos` | Открылся |
| `/staff/b/:branch_slug/products/:id/edit` | Открылся |
| `/staff/b/:branch_slug/products/:id` | Открылся |
| `/staff/b/:branch_slug/products/bulk` | Открылся |
| `/staff/b/:branch_slug/products/collections` | Открылся |
| `/staff/b/:branch_slug/products/modifiers` | Открылся |
| `/staff/b/:branch_slug/products/new` | Открылся |
| `/staff/b/:branch_slug/products/operations` | Открылся |
| `/staff/b/:branch_slug/products/stops` | Открылся |
| `/staff/b/:branch_slug/products/suggested` | Открылся |
| `/staff/b/:branch_slug/products/tags/:id/edit` | Открылся |
| `/staff/b/:branch_slug/products/tags/new` | Открылся |
| `/staff/b/:branch_slug/products/tags` | Открылся |
| `/staff/b/:branch_slug/products` | Открылся |
| `/staff/b/:branch_slug/promotions/:id/codes` | Открылся |
| `/staff/b/:branch_slug/promotions/:id/edit` | Открылся |
| `/staff/b/:branch_slug/promotions/new/first-order` | Перенаправление |
| `/staff/b/:branch_slug/promotions/new/full` | Открылся |
| `/staff/b/:branch_slug/promotions/new` | Открылся |
| `/staff/b/:branch_slug/promotions/sale` | Открылся |
| `/staff/b/:branch_slug/promotions` | Открылся |
| `/staff/b/:branch_slug/statistics` | Открылся |
| `/staff/b/:branch_slug/stocks/:id/edit` | Открылся |
| `/staff/b/:branch_slug/stocks/new` | Открылся |
| `/staff/b/:branch_slug/stocks` | Открылся |
| `/staff/branches/:slug/edit/:section` | Открылся |
| `/staff/branches/:slug/edit` | Открылся |
| `/staff/branches/new` | Открылся |
| `/staff/branches/select` | Открылся |
| `/staff/branches` | Открылся |
| `/staff/clients/:id/edit` | Открылся |
| `/staff/clients/:id` | Открылся |
| `/staff/clients/new` | Открылся |
| `/staff/clients` | Открылся |
| `/staff/dashboard` | Открылся |
| `/staff/diagnostics` | Открылся |
| `/staff/employee/:id/edit` | Открылся |
| `/staff/employee/new` | Открылся |
| `/staff/employee` | Открылся |
| `/staff/franchise/:section` | Открылся |
| `/staff/franchise/android` | Открылся |
| `/staff/franchise/documents/:kind` | Открылся |
| `/staff/franchise/printing/:type` | Открылся |
| `/staff/franchise/printing` | Открылся |
| `/staff/franchise` | Открылся |
| `/staff/integrations/dadata` | Открылся |
| `/staff/integrations/yandex-ads` | Открылся |
| `/staff/integrations/yandex-eda` | Открылся |
| `/staff/integrations/yookassa` | Открылся |
| `/staff/integrations/zvonok` | Открылся |
| `/staff/integrations` | Открылся |
| `/staff/logs/errors` | Открылся |
| `/staff/logs/raw` | Открылся |
| `/staff/logs` | Открылся |
| `/staff/marketing/:id/edit` | Открылся |
| `/staff/marketing/:id` | Открылся |
| `/staff/marketing/bonuses` | Открылся |
| `/staff/marketing/new` | Открылся |
| `/staff/marketing/policies` | Открылся |
| `/staff/marketing` | Открылся |
| `/staff/roles/:id/edit` | Открылся |
| `/staff/roles/new` | Открылся |
| `/staff/roles` | Открылся |
| `/staff/segments/:id/edit` | Открылся |
| `/staff/segments/:id` | Открылся |
| `/staff/segments/new` | Открылся |
| `/staff/segments` | Открылся |
| `/staff/settings/data-system` | Открылся |
| `/staff/settings/data-transfer` | Открылся |
| `/staff/settings` | Открылся |
| `/staff/statistics` | Открылся |
