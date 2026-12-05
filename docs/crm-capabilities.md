# CRM capabilities and consumers

| Capability or provider callback | Frontpad | Iiko | Rkeeper | Current consumer |
| --- | --- | --- | --- | --- |
| Order delivery and idempotency | Synchronous, non-idempotent | Pending confirmation, idempotent | Success or pending confirmation, non-idempotent | `Crm.deliver/2`, `Crm.SyncWorker`, confirmation workers |
| `cancel` | — | Yes | Yes | `Crm.OrderSubscriber`, order command worker |
| `update_comment` | — | Yes | Yes | `Oms.OrderLock`, `Crm.OrderSubscriber`, order command worker |
| `update_time` | — | Yes | — | `Oms.OrderLock`, `Crm.OrderSubscriber`, order command worker |
| `update_items`, `update_address`, `update_payments` | — | — | — | `Oms.OrderLock` and `Crm.OrderSubscriber` consult the declared capabilities |
| `own_pos` | — | Yes | Yes | `Gateway` assigns ownership of POS and receipts |
| `delivery` | — | Yes | Yes | `Gateway` assigns ownership of couriers |
| Status mapping | Yes | Yes | Yes | Frontpad and Iiko webhooks use `Crm.status_for/3`. Rkeeper polling applies its own status map |
| Webhook | Yes | Yes | — | CRM webhook controller |
| Provider dictionaries | — | Organizations, terminals and payment types | Void reasons | `Crm.dictionaries/1` and provider settings screens |
| Catalog fetch | Yes | Yes | Yes | `Crm.Catalog` reads provider catalogs. Staff refresh and `CatalogPoller` currently use Frontpad |
| Menu import | — | Yes | Yes | `Crm.fetch_menu/1`, CRM menu import screen and `Gateway` |
| Stop list | Yes | Yes | Yes | `Crm.StopSync`, provider polling and `Gateway` |
| Health, error classification and rate limits | Provider health, classification and shared API-key limiter | Provider health and classification | Provider health and classification | Integration health checks, sync and command workers. Frontpad catalog requests also use its limiter |

Catalog reads use `Crm.Catalog.Provider`. Completed reads return a list of items, Rkeeper can return a pending task reference, and provider or transport failures return an error. A pending or unrecognized response leaves the saved catalog snapshot as it was. Refresh cooldown, gate generation checks and snapshot persistence belong to `Crm.Catalog`. Provider registration and embedded branch settings still use `frontpad`, `iiko` and `rkeeper`.
