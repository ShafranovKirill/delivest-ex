---
applies_to: "**"
read_when: "Delivest Server"
---

# Delivest Server

Phoenix обслуживает API и staff. Выбрать по [карте](.agents/00-index.md) два или три документа. В составе сборки соблюдать корневой AGENTS. В отдельной копии сверить [правила выпуска](https://github.com/ShafranovKirill/delivest/blob/6fe66f17a664aa05ca4d688532d63a6254c66c9a/AGENTS.md) (раздел Git workflow) и [ТЗ](https://app.notion.com/p/43a31ec95e4481dbb747ece4ed0e0da2).

Перед работой fetch и status, сохранить чужие изменения. Только отдельная codex/* от актуального develop в основной папке с учётом согласованной базы цепочки. Без дополнительных копий и worktree. Сначала собственный коммит, затем gitlink родителя. Миграции сверить по [Ecto](.agents/ecto.md). До «Пуш в Девелоп» только адресные проверки, без полного preflight, E2E, push, merge и PR. Force push запрещён. Релиз через develop → main с обязательными проверками. Production только из main с разрешением. Не отправлять сообщения и не выполнять разрушительные действия без согласования.

При изменении прав сверить отказ. Прямое доверие событию браузера выявлять на ревью.

Проверка из server — `mix test test/delivest/identity/franchise_permission_test.exs`. CI сборки запускает ExUnit. Новые границы проверять на ревью до внедрения автоматических ограничений.
