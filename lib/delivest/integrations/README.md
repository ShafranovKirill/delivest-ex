# Интеграции

Все внешние сервисы живут в `lib/delivest/integrations/<сервис>/`. У каждого своя папка, свои настройки и свой `README.md` с документацией API.

| Сервис | Папка | Зачем | Настройки | Документация |
|---|---|---|---|---|
| Frontpad | `frontpad/` | CRM: заказы, статусы, сверка меню | на филиал, `branch_info.crm.frontpad` | [frontpad/README.md](frontpad/README.md) |
| iiko | `iiko/` | CRM и POS: заказы, статусы, стоп-лист, меню (не подключена) | на филиал | [iiko/README.md](iiko/README.md) |
| r_keeper | `rkeeper/` | POS через облачный шлюз White Server: заказы, статусы опросом, стоп-лист (не подключена) | на филиал | [rkeeper/README.md](rkeeper/README.md) |
| Zvonok | `zvonok/` | Вход клиента по звонку | общие, таблица `zvonok_settings` | [zvonok/README.md](zvonok/README.md) |
| DaData | `dadata/` | Подсказки адресов, геокодинг | общие, таблица `dadata_settings` | [dadata/README.md](dadata/README.md) |
| Яндекс Еда | `yandex_eda/` | Входящий канал: заказы из Яндекс Еды и Delivery Club (в разработке) | на филиал | [yandex_eda/README.md](yandex_eda/README.md) |
| Яндекс Доставка | `yandex_delivery/` | Курьерский провайдер: вызов курьера на заказ | на филиал, `branch_info.yandex_delivery` | [yandex_delivery/README.md](yandex_delivery/README.md) |
| АТОЛ Онлайн | `atol_online/` | Облачная касса: фискальные чеки 54-ФЗ (в разработке) | на филиал | [atol_online/README.md](atol_online/README.md) |
| ЮKassa | `yookassa/` | Онлайн-оплата и чеки по ней (не подключена) | на филиал | [yookassa/README.md](yookassa/README.md) |
| Яндекс Директ и Метрика | `yandex_ads/` | F04: документация API подготовлена, адаптер не реализован | не настроены | [yandex_ads/README.md](yandex_ads/README.md) |

Все HTTP-запросы идут через `Delivest.HTTP.Client`. В тестах он подменяется через `Req.Test.stub(Delivest.HTTP.Client, ...)`.

---

## Общий набор

Части, которые нужны каждой интеграции, сделаны один раз.

| Часть | Модуль | Как пользоваться |
|---|---|---|
| Журнал запросов | `Integrations.Journal`, таблица `integration_requests` | Исходящий: `Client.post(path, body, journal: :iiko)`. Входящий: plug `IntegrationJournal` в маршруте. Филиал и заказ — `Journal.scope([branch_id: ..., order_id: ...], fun)`. Секреты маскируются по имени ключа (`Journal.Mask`). Хранится как технические логи (`Logs.PruneWorker`). В админке — `IntegrationLive.JournalComponent` |
| Токены | `Integrations.TokenCache` | `TokenCache.run({:iiko, api_login}, issue, fn token -> ... end)`. `issue` возвращает `{:ok, token, ttl}`. Обновление заранее (10% срока, не больше 5 мин) и один повтор на 401 или своём `expired?` |
| Вебхуки | `Integrations.Inbox`, таблица `integration_inbox` | Контроллер проверяет токен и зовёт `Inbox.accept(provider, event_id, branch_id, payload)`, отвечает 200. Повтор того же события — `:duplicate`. Обработка — `Inbox.Worker` → `handle_inbox/1` модуля из `@handlers` в `inbox.ex`, до 8 попыток |
| Опрос | `Integrations.Poller` | Модуль с `key/0`, `targets/0`, `poll/1`, `interval/0` в `@modules` в `poller.ex` и cron `Poller.Worker` с `args: %{poller: "<key>"}`. `poll/1`: `:done` — стоп, `:more` — снова через `interval/0`, `{:snooze, сек}`, `{:error, _}` — повтор Oban. Одна задача на цель |
| Ошибки | `Integrations.Error` | `classify_error/1` провайдера возвращает `:permanent`, `:retry`, `{:snooze, сек}` или `:auth`. Неизвестное — в `Error.classify/1`: 401/403 → `:auth`, 429 → snooze, 5xx и сеть → retry, остальные 4xx → permanent |
| Проверка связи | `Integrations.Health`, таблица `integration_health` | Колбэк `health_check(settings)` → `:ok` или `{:error, _}`. Кнопка «Проверить подключение» — `IntegrationLive.HealthComponent`, статус на карточке интеграции. `:auth` из задачи (`Health.auth_failed/3`) показывает на карточке «Переподключите», успешный запрос снимает (`Health.recovered/2`) |
| Контрактные тесты | тег `:<provider>_contract` и `:contract` | `make contract P=atol`. Доступы — в `server/.env.contract` (не в git). В обычный `mix test` и CI не входят |

Подключены: журнал — Frontpad, Яндекс Еда, Яндекс Доставка, Zvonok; токены — push API Яндекс Еды; inbox — вебхук статусов Frontpad; опрос — журнал заявок Яндекс Доставки (`yandex_delivery`) и стоп-лист CRM (`crm_stops`); проверка связи — Frontpad, Яндекс Еда, Яндекс Доставка. DaData в журнал не пишется: подсказка на каждую букву адреса. Zvonok обрабатывает вебхук сразу: клиент ждёт входа.

### Правила для любой интеграции

- Все HTTP — через `Delivest.HTTP.Client` с `journal:`.
- Исходящий запрос, меняющий данные, — с ключом идемпотентности, если провайдер его поддерживает (iiko `order.id`, ЮKassa `Idempotence-Key`, АТОЛ `external_id`).
- Вебхук — только сигнал: по нему перечитываем объект у провайдера.
- Изменение, пришедшее от провайдера, не отправляется обратно ему же (`Events.Event.from?/3`).
- Секреты в настройках — `redact: true`, в журнале — маска.
- У провайдера `README.md` с доступом, тестовой средой, таблицами полей и статусов, `docs/` с исходной документацией.

---

## CRM

Слой `crm/` ничего не знает о конкретной CRM. Он отвечает за доставку заказа, повторы, статусы и сверку меню, а всё специфичное делает модуль провайдера.

```
Заказ в приложении
  │  Oms.create_order + Crm.prepare_order: заказ с CRM pending и событие order.created в одной транзакции
  │  Event delivery ставит Oban-задачу; recovery хранится в БД
  ▼
Crm.SyncWorker ── Crm.deliver ── Throttle ── Provider.deliver_order(order, settings)
  │                                              │
  │  ok    → SyncState.sent (external_id, номер, предупреждения)
  │  error → Provider.classify_error → :permanent | :retry | {:snooze, сек} | :auth
  ▼
CRM меняет статус → POST /integrations/crm/:provider/:token
  │  CrmWebhookController → Crm.handle_webhook → Provider.handle_webhook → Inbox.accept
  ▼
Inbox.Worker → handle_inbox
  ▼
SyncState.remote_status → статус заказа в приложении
```

### Статус заказа в CRM

Статус заказа, переданного в CRM, всегда берётся из CRM (`OrderStatus.current/1`):

| Состояние | Наш статус |
|---|---|
| Ещё не передан | `created` |
| Передан (`crm.status = sent`), кода от CRM не было | `accepted` — CRM приняла заказ, значит он на кухне |
| CRM прислала код статуса | статус по таблице кодов филиала, в том числе `accepted` |
| Код не сопоставлен | предыдущий статус, в карточке заказа предупреждение |

### Модули

| Модуль | Отвечает за |
|---|---|
| `Crm` | Фасад: создание заказа, доставка, классификация ошибок, вебхуки, URL вебхука |
| `Crm.Registry` | Единственный список провайдеров. Из него строятся настройки филиала, Enum провайдеров и карточки в админке |
| `Crm.Provider` | Behaviour, который реализует каждая CRM |
| `Crm.BranchSettings` | Настройки CRM филиала: `enabled`, `provider` и по embed на каждого провайдера из реестра |
| `Crm.SyncWorker` | Oban-задача доставки заказа, backoff 10–130 с, до 7 попыток. `:auth` — сразу ошибка и «Переподключите» на карточке |
| `Crm.SyncState` | Запись результата в `order.crm` и в аудит |
| `Crm.Lookup` | Поиск филиала по токену вебхука и заказа по внешнему id, общий для всех CRM |
| `Crm.OrderNotes` | Примечание для курьера: домофон, комментарий к адресу, комментарий к заказу |
| `Crm.Throttle` | Интервал между запросами к одному аккаунту CRM |
| `Crm.Catalog`, `Crm.CatalogCheck` | Снимок меню CRM и сверка с меню приложения |

### Единый адрес

Адрес хранится в одном формате, `Delivest.Oms.Order.Address`. В заказе он лежит JSON в `orders.address`, у клиента — колонками в `client_addresses`.

| Поле | Что это |
|---|---|
| `city`, `street`, `house` | Город, улица с типом («ул Ленина»), дом с корпусом («10 к 2») |
| `entrance`, `floor`, `apartment`, `intercom` | Подъезд, этаж, квартира, домофон |
| `comment` | Комментарий к адресу («вход со двора») |
| `latitude`, `longitude` | Координаты |
| `formatted` | Полная строка адреса от DaData |
| `fias_id` | ФИАС дома: один и тот же дом у разных клиентов совпадает |
| `postal_code`, `district` | Индекс, район города |
| `geo_precision` | Точность координат DaData `qc_geo`: 0 — точные, 5 — не определены |

Поля DaData заполняются, только когда адрес выбран из подсказки или пином на карте. Если адрес изменили руками, клиент присылает их пустыми.

Каждая CRM переводит этот адрес в свой формат сама, в своей папке. Пример — `frontpad/address_fields.ex`. Всё, для чего у CRM нет поля, уходит в примечание через `Crm.OrderNotes`.

### Как добавить CRM

1. Создать `lib/delivest/integrations/<crm>/` с модулем `Delivest.Integrations.<Crm>` и `@behaviour Delivest.Integrations.Crm.Provider`.
2. Реализовать обязательные колбэки:
   - `key/0` — атом провайдера, он же ключ настроек и сегмент URL вебхука (`:iiko`);
   - `name/0` — название для админки;
   - `settings_schema/0` — embedded-схема настроек с `changeset(settings, attrs, required?)`;
   - `configured?/1` — подключена ли CRM (обычно задан ключ API);
   - `deliver_order/2` — отправка заказа, `{:ok, %{external_id: ...}}` или `{:pending, ref}`, если CRM подтверждает позже;
   - `classify_error/1` — какие ошибки повторять, `:auth` — неверный ключ;
   - `health_check/1` — дешёвый запрос на чтение для кнопки «Проверить подключение»;
   - `rate_limit/1` — `{ключ_аккаунта, интервал_мс}` или `nil`.
3. Если CRM присылает статусы: `handle_webhook/2` проверяет токен и кладёт событие в `Inbox`, обработка — `handle_inbox/1`. Поле `webhook_token` в настройках находит `Crm.Lookup`, ссылка строится через `Crm.webhook_url(key(), token)`.
4. Необязательные колбэки:
   - `idempotent?/0` — можно ли повторить создание с тем же id. Неподтверждённый за 5 минут заказ (`crm.status = confirming`) отправляется снова, иначе помечается ошибкой;
   - `capabilities/0` — `:cancel`, `:update_items`, `:update_comment`, `:update_address`, `:update_time`, `:update_payments`;
   - `cancel_order/3` и `update_order/3` — вызываются `Crm.CommandWorker` по событиям `order.cancelled` и `order.updated`, правка получает только разрешённые поля;
   - `status_map/1` — код статуса CRM → наш статус, `Crm.status_for/3`;
   - `dictionaries/1` — справочники CRM (типы оплат, заказа, причины отмены).

   Подтверждение асинхронного создания — `Crm.confirm_order(order, %{external_id: ...})` или `Crm.reject_order(order, error)` из вебхука или опроса.
5. Если CRM отдаёт меню: `catalog_source/1` и `fetch_catalog/1`.
6. Добавить модуль в `@modules` в `crm/registry.ex`. Embed в настройках филиала, значение Enum и карточка на странице интеграций появятся сами.
7. Админка: LiveView настроек в `lib/delivest_web/live/staff/integration_live/`, маршрут в `router.ex` и клауза `provider_path/1` в `integration_live/index.ex`.
8. Написать `README.md` по образцу Frontpad: API, лимиты и таблица соответствия наших полей полям CRM.

Новая CRM ничего не меняет у других. Её настройки лежат в отдельном embed, вебхук идёт на свой сегмент URL, а ошибки классифицирует она сама.

### Артикулы товаров

Артикулы CRM хранятся в таблице `product_external_ids`: товар, филиал, `provider` и `external_id`. У товара может быть по артикулу на каждую CRM. Поэтому артикулы новой CRM можно заполнить заранее, пока работает старая, и переключиться без простоя.

- База запрещает повторять артикул одной CRM внутри филиала: `unique (branch_id, provider, external_id)`.
- `Net.ProductCrmIds.by_product(product_ids, provider, branch_id)` возвращает филиальные артикулы товаров для отправки заказа и сверки меню, `by_external_id(branch_id, provider)` делает обратный поиск, например для стоп-листа.
- В форме товара поле артикула строится для каждой CRM из `Crm.Registry`, а колонка «CRM ID» массового импорта пишет в активную CRM филиала.

### Стоп-лист

Стоп-лист филиала — таблица `product_stops`: товар, филиал, `source` (`manual` или ключ CRM), `until` (пусто — до снятия) и кто поставил. Товар недоступен, если он в стопе хотя бы из одного источника.

| Источник | Как ставится | Как снимается |
|---|---|---|
| `manual` | В списке товаров: «До конца дня» (до 05:00 по местному времени) или «До снятия» | Кнопкой «Снять» или само в 05:00 |
| CRM | `Crm.StopSync` раз в 10 минут (`Crm.StopPoller`) и кнопкой «Обновить сейчас» | В CRM. У нас только читается |

- Провайдер, который отдаёт стоп-лист, реализует необязательные `stops_enabled?/1` и `fetch_stops/1` (список артикулов). Артикулы переводятся в товары через `ProductCrmIds.by_external_id/2`, несвязанные показываются на странице CRM.
- Если CRM не ответила, последний стоп-лист остаётся. Если опцию выключили, стопы этой CRM удаляются.
- Стоп проверяется при добавлении в корзину и при создании заказа: `Oms.Orders.StopGuard`, ошибка `product_unavailable`. Подарки акций не проверяются, редактирование заказа тоже.
- В меню клиента флаг `stopped` добавляется к каждому запросу, в кэш меню он не попадает.
- Любое изменение рассылается в `branch_products:<branch_id>` как `:stops_changed`.

---

## Каналы продаж

Каналы — входящие интеграции: агрегатор присылает заказ нам, а мы основная система. Слой `channels/` устроен как CRM:

| Модуль | Отвечает за |
|---|---|
| `Channels.Registry` | Список каналов. Из него строятся допустимые источники заказа и настройки каналов филиала |
| `Channels.Channel` | Behaviour канала: `key/0`, `name/0`, `settings_schema/0`, `configured?/1`, `stops_changed/1`, `menu_changed/1` |
| `Channels.BranchSettings` | Настройки каналов филиала, `branch_info.channels`, по embed на канал |
| `Channels.ChannelProduct` | Таблица `channel_products`: товар включён в меню канала и его цена в канале |
| `Channels.Products` | Чтение и изменение `channel_products` |

Протокол каждого канала свой (у Яндекса мы сервер), поэтому маршруты и контроллеры канал добавляет сам. Подключённые каналы: [Яндекс Еда](yandex_eda/README.md).

### Изменения меню и стоп-листа

Каналы, которые сами забирают у нас меню, узнают об изменениях через `Channels`:

- `Channels.stops_changed/1` — из `Net.Stops` при любом изменении стоп-листа филиала (ручной стоп, синхронизация с CRM).
- `Channels.menu_changed/1` — из `Net.Products` и `Net.Categories` при изменении товаров и категорий филиала.

Каждый канал решает сам, что делать. Яндекс Еда ставит `MenuReloadWorker`: стоп-лист перечитывается сразу, меню с задержкой 10 с, чтобы серия правок ушла одним запросом.

### Источник заказа

`orders.source`: `app` (приложение), `staff` (админка) или ключ канала. Источник ставит сервер через опцию `source:` в `Oms.create_order/2`, из параметров запроса он не берётся. Данные канала лежат в `orders.channel` (`Oms.Order.ChannelSync`): внешний id, номер, площадка, схема доставки, статус от канала и детали. Пара (канал, внешний id) уникальна, поэтому повтор того же заказа от агрегатора вернёт ошибку, а не дубль.

### Маршруты

`Crm.BranchSettings.sources` — какие источники передаются в CRM филиала, по умолчанию `app` и `staff`. Каналы по умолчанию выключены, чтобы не задвоить заказы, если агрегатор уже подключён к CRM напрямую. Включаются на странице `/staff/integrations/routes`: слева источники с числом заказов и ошибок за сегодня, справа CRM.

### Приоритет статусов

`Oms.OrderStatus.current/1`: статус кухни (заказ или CRM) и статус канала, который может только продвинуть заказ вперёд (`delivering`, `completed`) или отменить его. Статус от CRM тоже не откатывается назад, кроме отмены, а несопоставленный код сохраняет прежний статус. Если канал отменил заказ, который уже в CRM, а у CRM нет отмены через API, `Crm.manual_cancel_required?/1` включает в карточке заказа тревогу «отмените вручную».

### Ограничения

- `Throttle` не ждёт внутри задачи Oban: если слот аккаунта ещё не наступил, воркер получает `{:snooze, секунды}` и освобождает очередь `:crm`. Слот резервируется только в момент реального вызова, поэтому ожидание одного аккаунта не тормозит заказы других филиалов.
