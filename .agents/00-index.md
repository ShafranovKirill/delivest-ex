---
applies_to: "**"
read_when: "Выбор документов server"
---

# Выбор документов server

Команды выполняются в корне server. Тест только HTTP пропустит повтор возврата. Проверить запись и повтор отдельно.

| Задача | Документы | Проверка |
|---|---|---|
| Возврат | [Payments](payments.md), [Ecto](ecto.md), [провайдер](integrations.md) | Команда ниже |
| Схема | [Ecto](ecto.md), [Phoenix](phoenix.md) | В сборке `python3 scripts/test-release-upgrade.py` |
| Отзыв доступа, формы | [Экран](liveview.md), [транспорт](phoenix.md) | `mix test test/delivest_web/live/staff/network_operations_live_test.exs` |
| Worker | [OTP](elixir.md), [повторы](integrations.md) | `mix test test/delivest/analytics/reports_test.exs` |

Проверка из server — `mix test test/delivest/payments_test.exs test/delivest/payments/online_fiscal_test.exs`. CI сборки запускает ExUnit. Новые границы проверять на ревью до внедрения автоматических ограничений.
